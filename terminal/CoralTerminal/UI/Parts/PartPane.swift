import AppKit
import CoralKit
import CoralParts
import SwiftUI

/// A Part in the right pane of a tab (P2.6, docs/36 §10.2 `pane`; Figma "Make it yours" A1, A3): its name and what
/// version shows, the Part's own area, and when the newest edit didn't load, the banner over the last good one and
/// the way to its error. The frame around the Part is Coral's; the Part draws only inside `PartSurface`.
///
/// It is a pick target (P3.3): pick mode outlines it, and its foot, head and empty area offer "Change this…". When it
/// stopped or didn't load, the foot offers Fix with the tab's agent, Try again and Show files.
struct PartPane: View {
    let id: String
    /// The free data its `view()` gets (`PartData.snapshot`).
    let data: JSONValue
    /// The tab it shows beside: whose agent Fix asks, and what pick mode points at. Nil for a view that is a whole tab
    /// of its own (P4.1, Figma P3): it takes the canvas, with its mark and "Move to…" in the head and no ×.
    let tab: TabItem?
    /// The project it shows, where its powers run: the tab's, else the open one's.
    var project: String? = nil
    let ui: WorkspaceUI
    let onClose: () -> Void

    @State private var showsError = false
    /// Fix takes "Change this…"'s place the moment a problem shows, and unlike it sends at once: for a beat after
    /// it appears it takes no click, so one already on its way to "Change this…" sends nothing.
    @State private var fixArmedAt = Date.distantPast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The changed bar (V1.2, Figma X2): Before shows, and what it drew of the version the person kept (nil while
    /// it draws). One drawing at a time.
    @State private var showsBefore = false
    @State private var before: ModVersion.Drawing?
    @State private var drawing: Task<Void, Never>?
    @State private var putting = false
    /// How many kept changes the bar's Undo takes back.
    @State private var undoCount = 0

    private var manager: PartsManager { .shared }

    /// The version this mod was last kept at, while a change from outside is on it.
    private var baseline: String? {
        guard manager.isAvailable, let history = ui.history else { return nil }
        // Both observed: a pane drawn before History opened shows its bar once it does.
        let mark = history.baselines.all[id]
        return history.baselines.running ? mark : nil
    }

    var body: some View {
        let part = manager.parts[id]
        VStack(spacing: 0) {
            head(part)
            Rectangle().fill(Theme.canvasHairline).frame(height: 1)
            VStack(alignment: .leading, spacing: 0) {
                if let baseline {
                    changedBar(baseline)
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }
                if let problem = part?.problem, part?.tree != nil {
                    banner(problem)
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }
                ZStack {
                    if showsBefore, baseline != nil {
                        beforeContent(part)
                            .transition(.opacity)
                    } else {
                        content(part)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                // Before and After cross-fade (150 ms; with Reduce Motion it is the same fade).
                .animation(.easeInOut(duration: 0.15), value: showsBefore)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .animation(reduceMotion ? Motion.hover : Motion.standard, value: baseline)
            // While Parts run, always: "Change this…" (in the head of a whole tab), or the ways out of a problem.
            if (manager.isAvailable && tab != nil) || part?.problem != nil {
                Rectangle().fill(Theme.canvasHairline).frame(height: 1)
                foot(part)
            }
        }
        .background {
            // The pane's empty area (the view's own nodes keep their own menus).
            Theme.canvas.contextMenu { menuItems(part) }
        }
        .pickTarget(target, name: part?.name ?? id)
        .animation(reduceMotion ? Motion.hover : Motion.standard, value: part?.problem)
        .onAppear {
            manager.setData(data, for: id, project: tab?.projectID ?? project)
            manager.appeared(id, window: ObjectIdentifier(ui))
        }
        .onDisappear {
            manager.disappeared(id, window: ObjectIdentifier(ui))
            // Leaving the pane: After again, and no drawing goes on.
            showBefore(false)
        }
        // A new change, or the mark gone: After again.
        .onChange(of: part?.loadedAt) { _, _ in showBefore(false) }
        .onChange(of: baseline) { _, _ in showBefore(false) }
        .task(id: "\(baseline ?? "")|\(part?.loadedAt?.timeIntervalSince1970 ?? 0)") {
            guard baseline != nil, let history = ui.history else { return }
            undoCount = await history.changesSinceBaseline(of: id)
        }
        .onChange(of: data) { _, new in manager.setData(new, for: id, project: tab?.projectID ?? project) }
        .onChange(of: part?.problem == nil) { _, fine in
            if fine { showsError = false } else { fixArmedAt = Date().addingTimeInterval(0.6) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(part?.name ?? id)
    }

    @ViewBuilder private func head(_ part: PartShown?) -> some View {
        if tab == nil {
            // A whole tab (Figma P3): the head a tab has, with the view's mark where the agent's would be.
            HStack(spacing: 10) {
                YoursMark(size: 30)
                    .padding(.horizontal, 2)
                VStack(alignment: .leading, spacing: 1) {
                    Text(part?.name ?? id)
                        .font(TypeScale.name)
                        .tracking(-0.2)
                        .foregroundStyle(Theme.textPrimary)
                    Text(part?.problem != nil && part?.tree != nil ? "Last good version" : "Whole tab")
                        .font(TypeScale.rowSubtitle)
                        .foregroundStyle(Theme.textTertiary)
                }
                .lineLimit(1)
                Spacer(minLength: 12)
                if manager.isAvailable, part?.problem == nil {
                    CTButton("Change this…", key: "⇧⌘E") { change(part) }
                        .fixedSize()
                }
                if let actions = ui.actions {
                    Menu {
                        YoursSlotItems(id: id, ui: ui, actions: actions)
                        Divider()
                        Button("Remove from window") { ui.removeYours(id) }
                    } label: {
                        Text("Move to…")
                            .font(TypeScale.chip)
                            .foregroundStyle(Theme.textPrimary)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .padding(.horizontal, 11)
                    .frame(height: 28)
                    .background(Theme.overlay(0.06), in: .rect(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.canvasHairline, lineWidth: 1))
                    .fixedSize()
                    .accessibilityLabel("Move \(part?.name ?? id) to")
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, 14)
            .padding(.vertical, 10)
            .contentShape(.rect)
            .yoursDraggable(id, ui: ui)
            .contextMenu { menuItems(part) }
        } else {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(part?.name ?? id)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    Text(subtitle(part))
                        .font(TypeScale.small)
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                GlyphButton(glyph: "×", help: "Close", action: onClose)
            }
            .padding(.leading, 18)
            .padding(.trailing, 12)
            .padding(.vertical, 9)
            .contentShape(.rect)
            .yoursDraggable(id, ui: ui)
            .contextMenu { menuItems(part) }
        }
    }

    // MARK: The changed bar (V1.2, Figma X2)

    private func changedBar(_ baseline: String) -> some View {
        // ⌘Z shows only when it does exactly what Undo does: one change, and it is the window's newest step.
        ChangedBar(who: ChangedBar.outside, before: showsBefore, undoKey: undoCount == 1 && ui.newestStepIsHistory(of: id),
                   changes: max(undoCount, 1),
                   running: putting, show: { showBefore($0) }, undo: { putBack(to: baseline) }, keep: { ui.history?.keep(id) })
    }

    /// Before: the version the person kept, drawn read-only (`ModVersion`); After: the mod as it runs.
    private func showBefore(_ on: Bool) {
        drawing?.cancel()
        drawing = nil
        guard on, let history = ui.history, let store = history.store, let baseline else {
            if showsBefore { showsBefore = false }
            before = nil
            return
        }
        showsBefore = true
        before = nil
        let (id, data, client, scratch) = (id, data, manager.client, ModVersion.scratch(beside: history.folder))
        drawing = Task {
            let drawn = await ModVersion.draw(id, at: baseline, store: store, data: data, client: client, scratch: scratch)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.15)) { before = drawn }
        }
    }

    /// The bar's Undo: the mod's files as the person kept them, one commit, said in the window's toast.
    private func putBack(to baseline: String) {
        guard let history = ui.history, !putting else { return }
        putting = true
        Task {
            let result = await history.putBackMod(id, to: baseline)
            putting = false
            ui.sayHistory(result)
        }
    }

    @ViewBuilder private func beforeContent(_ part: PartShown?) -> some View {
        let name = part?.name ?? id
        switch before {
        case nil:
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        case .drawn(let tree, let assets)?:
            // Read-only: nothing pressed or typed reaches anything.
            PartSurface(tree: tree, host: ModVersion.host(assets: assets), name: name, keyboard: false)
                .allowsHitTesting(false)
                .accessibilityLabel("\(name) as you kept it")
        case .missing?:
            EmptyStateBlock(title: "No \(name)", line: nil, compact: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .didntLoad?:
            EmptyStateBlock(title: ModVersion.didntLoadWords, line: nil, compact: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .couldntDraw?:
            EmptyStateBlock(title: ModVersion.couldntDrawWords, line: nil, compact: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Make it yours (P3.3)

    private var target: PickTarget { tab.map { .part(id: id, tab: $0.id) } ?? .placed(id: id) }

    /// The right-click menu: "Change this…", and where the view sits (P4.1).
    @ViewBuilder private func menuItems(_ part: PartShown?) -> some View {
        changeItem(part)
        if let actions = ui.actions {
            Divider()
            YoursMoveItems(id: id, ui: ui, actions: actions)
            ModMuteItems(id: id)
            if ui.layout.slot(of: id) != nil {
                Button("Remove from window") { ui.removeYours(id) }
            }
        }
    }

    /// The request box, beside this pane, about this view. `words`: a start (Fix… on a Terminal tab).
    private func change(_ part: PartShown?, words: String = "") {
        ui.openAsk(.part(id: id, name: part?.name ?? id), anchor: target, words: words)
    }

    @ViewBuilder private func changeItem(_ part: PartShown?) -> some View {
        if manager.isAvailable {
            Button("Change this…") { change(part) }
            if ui.canShare(mod: id) { Button("Share…") { ui.openShare(.mod(id), name: part?.name ?? id) } }
        }
    }

    /// "Last good version · 2 min ago", or "2 min ago". No word for the thing itself, and none for whose it is: to
    /// the person it is a piece of their Coral (the user, 2026-11-10 and 2026-11-12); the line says how fresh it is.
    private func subtitle(_ part: PartShown?) -> String {
        var words: [String] = []
        if case .edit = part?.problem, part?.tree != nil { words.append("Last good version") }
        if let loaded = part?.loadedAt {
            words.append(loaded.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))
        }
        return words.joined(separator: " · ")
    }

    private func banner(_ problem: PartShown.Problem) -> some View {
        HStack(spacing: 10) {
            Circle().fill(Theme.needs).frame(width: 8, height: 8).accessibilityHidden(true)
            Text(Self.title(problem, name: manager.parts[id]?.name ?? id))
                .font(TypeScale.body)
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Theme.needs.opacity(0.08), in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.needs.opacity(0.22), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    static func title(_ problem: PartShown.Problem, name: String) -> String {
        switch problem {
        case .edit: "The new edit didn't load. Showing the last good one."
        case .stopped: "\(name) stopped. Showing its last view."
        }
    }

    @ViewBuilder private func content(_ part: PartShown?) -> some View {
        if showsError, let problem = part?.problem {
            ScrollView {
                Text(problem.text)
                    .font(TypeScale.mono(12))
                    .foregroundStyle(Theme.textSecondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
            .transition(.opacity)
        } else if let part, part.tree != nil {
            PartSurface(tree: part.tree, host: manager.host(for: id, project: tab?.projectID ?? project, tab: tab?.id), name: part.name)
                .transition(.opacity)
        } else if let problem = part?.problem {
            // Nothing of it ever loaded: the reason is all there is to show.
            EmptyStateBlock(title: "\(part?.name ?? id) didn't load", line: problem.text, compact: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
        } else if part == nil {
            EmptyStateBlock(title: "Nothing named \(id)", line: nil, compact: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// No problem: "Change this…". A problem: Fix with the tab's agent first ("Fix…" on a Terminal tab, which opens
    /// the box for the person to pick one), then See error while something shows, Try again after a stop, Show files
    /// when nothing ever loaded, and the error file's name at the end.
    private func foot(_ part: PartShown?) -> some View {
        HStack(spacing: 8) {
            if let problem = part?.problem {
                let hasTree = part?.tree != nil
                let trouble = PartAsks.trouble(problem, hasTree: hasTree)
                if manager.isAvailable {
                    if let tab, tab.isAgent {
                        CTButton("Fix with \(tab.agentName)") {
                            guard Date() >= fixArmedAt else { return }
                            let name = part?.name ?? id
                            Task { await ui.fix(id, name: name, trouble: trouble, tab: tab) }
                        }
                    } else {
                        CTButton("Fix…") { change(part, words: PartRequest.fixWords(trouble)) }
                    }
                }
                if hasTree {
                    CTButton(showsError ? "Hide error" : "See error") {
                        withAnimation(reduceMotion ? Motion.hover : Motion.standard) { showsError.toggle() }
                    }
                }
                if case .stopped = problem, manager.isAvailable {
                    CTButton("Try again") { manager.retry(id) }
                }
                if !hasTree, manager.isAvailable {
                    CTButton("Show files") {
                        let url = URL(fileURLWithPath: PartAsks.filesPath(id, in: manager.folder))
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }
                Spacer(minLength: 8)
                Text(PartFiles.errorName)
                    .font(TypeScale.mono(11))
                    .foregroundStyle(Theme.textTertiary)
            } else {
                CTButton("Change this…", key: "⇧⌘E") { change(part) }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}
