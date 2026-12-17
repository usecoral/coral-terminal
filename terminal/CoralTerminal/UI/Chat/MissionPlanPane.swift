#if MISSIONS
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Read full plan (MS3.5, Figma M1.4 `1914:2070`): plan.md in a reading pane over the dimmed window, with an outline,
/// each step's brief as the card its agent gets, Edit (⌥⌘E), Save to repo, Export and Close (esc). Shown in the window
/// that holds the mission's lead (`MissionCards.reading`).
struct MissionPlanLayer: View {
    /// The tabs of this window: the pane shows only where the lead is.
    let tabs: Set<String>

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let reading = MissionCards.shared.reading.flatMap { tabs.contains($0.lead) ? $0 : nil }
        ZStack {
            if let reading {
                SlotDim(opacity: colorScheme == .dark ? 0.32 : 0.18) { MissionCards.shared.closePlan() }
                    .transition(.opacity)
                GeometryReader { proxy in
                    MissionPlanPane(mission: reading.mission)
                        .frame(width: min(812, proxy.size.width - 48), height: min(576, proxy.size.height - 48))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 12)))
                .id(reading.mission)
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.25, dampingFraction: 0.9),
                   value: reading?.mission)
        .allowsHitTesting(reading != nil)
    }
}

struct MissionPlanPane: View {
    let mission: String
    /// A document to show instead of the store's, for the Debug sample (`-SampleMissionCard 5`).
    var sample: MissionPlanDocument?

    @State private var document: MissionPlanDocument?
    @State private var current: String?
    @State private var editing = false
    @State private var draft = ""
    @State private var problem: String?
    @State private var saved: String?
    @State private var tops: [String: CGFloat] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            if let document { outline(document) }
            VStack(alignment: .leading, spacing: 0) {
                bar
                if editing { editor } else if let document { reader(document) } else { missing }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(MissionCardStyle.fill, in: .rect(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(MissionCardStyle.hairline, lineWidth: 1) }
        .clipShape(.rect(cornerRadius: 16, style: .continuous))
        .shadow(color: Theme.paneShadow, radius: 24, y: 10)
        .onAppear(perform: load)
        .onExitCommand { if editing { cancelEdit() } else { MissionCards.shared.closePlan() } }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel("Plan, \(document?.title ?? "")")
    }

    private func load() {
        document = sample ?? AgentActs.shared.planDocument(mission)
        current = document?.outline.first?.id
    }

    // MARK: Outline

    private func outline(_ document: MissionPlanDocument) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Outline")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(AskStyle.tertiary)
                .padding(.bottom, 8)
                .accessibilityAddTraits(.isHeader)
            ForEach(document.outline, id: \.id) { entry in
                Button { go(entry.id) } label: {
                    Text(entry.words)
                        .font(.system(size: 12.5, weight: current == entry.id ? .semibold : .regular))
                        .foregroundStyle(current == entry.id ? AskStyle.primary : AskStyle.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 25, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(editing)
                .accessibilityAddTraits(.isLink)
                .accessibilityLabel("Go to \(entry.words)")
            }
            Spacer()
        }
        .padding(.leading, 20)
        .padding(.trailing, 12)
        .padding(.top, 64)
        .frame(width: 170, alignment: .leading)
        .opacity(editing ? 0.4 : 1)
    }

    @State private var scrollTarget: String?

    private func go(_ id: String) {
        current = id
        scrollTarget = id
    }

    /// ⌘↑ ⌘↓: the section before or after the current one (M1.4's notes).
    private func step(_ by: Int) {
        guard let outline = document?.outline, !outline.isEmpty else { return }
        let i = outline.firstIndex { $0.id == current } ?? 0
        go(outline[max(0, min(outline.count - 1, i + by))].id)
    }

    // MARK: Bar

    private var bar: some View {
        HStack(spacing: 8) {
            Text("plan.md")
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .foregroundStyle(AskStyle.primary)
            Text(editing ? "Editing" : saved ?? document?.bar ?? "")
                .font(AskStyle.hintFont)
                .foregroundStyle(AskStyle.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
                .contentTransition(.opacity)
            Spacer(minLength: 8)
            if editing {
                AskButton(title: "Cancel", key: "esc") { cancelEdit() }
                AskButton(title: "Save", key: "⌘S", role: .primary) { saveEdit() }
                    .keyboardShortcut("s", modifiers: .command)
            } else {
                AskButton(title: "Edit", key: "⌥⌘E") { startEdit() }
                    .keyboardShortcut("e", modifiers: [.command, .option])
                    .disabled(document == nil)
                    .accessibilityHint("Edit the plan's Markdown. The lead hears what you changed.")
                AskButton(title: "Save to repo", key: nil) { saveToRepo() }
                    .disabled(document == nil)
                    .accessibilityHint("Writes a new file in the project's docs/plans folder. Nothing is committed.")
                AskButton(title: "Close", key: "esc") { MissionCards.shared.closePlan() }
            }
        }
        .frame(height: 30)
        .padding(.horizontal, 28)
        .padding(.top, 18)
        .padding(.bottom, 10)
        .background {
            // ⌘↑ ⌘↓ between sections, with no buttons of their own.
            Group {
                Button("") { step(-1) }.keyboardShortcut(.upArrow, modifiers: .command)
                Button("") { step(1) }.keyboardShortcut(.downArrow, modifiers: .command)
            }
            .opacity(0)
            .disabled(editing)
            .accessibilityHidden(true)
        }
    }

    // MARK: Reading

    private func reader(_ document: MissionPlanDocument) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    Text(document.title)
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(AskStyle.primary)
                        .accessibilityAddTraits(.isHeader)
                    if let problem { Text(problem).font(AskStyle.hintFont).foregroundStyle(Theme.failure) }
                    ForEach(document.sections) { section in
                        sectionView(section)
                            .id(section.id)
                            .background {
                                GeometryReader { g in
                                    Color.clear.preference(key: SectionTops.self,
                                                           value: [section.id: g.frame(in: .named("plan")).minY])
                                }
                            }
                    }
                    // "Saved in Coral · Export", as the card says it (M1.4): the plan stays in Coral; Export takes a copy.
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(document.footer)
                            .foregroundStyle(AskStyle.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Export") { export() }
                            .buttonStyle(.plain)
                            .foregroundStyle(AskStyle.secondary)
                            .accessibilityHint("Saves a copy of the plan as Markdown where you pick.")
                    }
                    .font(.system(size: 11.5))
                    .padding(.top, 4)
                }
                .environment(\.chatColumnWidth, 560)
                .textSelection(.enabled)
                .padding(.horizontal, 28)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .coordinateSpace(name: "plan")
            .onPreferenceChange(SectionTops.self) { tops = $0; follow() }
            .onChange(of: scrollTarget) { _, id in
                guard let id else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) { proxy.scrollTo(id, anchor: .top) }
                scrollTarget = nil
            }
        }
    }

    /// The outline marks the section at the top of the view as the reader scrolls.
    private func follow() {
        guard scrollTarget == nil, let outline = document?.outline else { return }
        let ids = Set(outline.map(\.id))
        let passed = tops.filter { ids.contains($0.key) && $0.value <= 60 }.max { $0.value < $1.value }?.key
        let next = passed ?? outline.first?.id
        if next != current { current = next }
    }

    @ViewBuilder
    private func sectionView(_ section: MissionPlanDocument.Section) -> some View {
        switch section.kind {
        case let .markdown(heading, body):
            VStack(alignment: .leading, spacing: 10) {
                if let heading {
                    Text(heading)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(AskStyle.primary)
                        .accessibilityAddTraits(.isHeader)
                }
                if !body.isEmpty { ReplyBlocks(blocks: ReplyBlock.make(body)) }
            }
        case .step(let step):
            briefCard(step, current: current == section.id)
        }
    }

    private func briefCard(_ step: MissionPlanDocument.Step, current: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("\(step.number) · \(step.title)")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(AskStyle.primary)
                Text(step.folders)
                    .font(MissionCardStyle.folderFont)
                    .foregroundStyle(AskStyle.tertiary)
                if let agent = step.agent {
                    let kind = AgentTrees.kind(agent, defaultKind: nil)
                    HStack(spacing: 5) {
                        if let kind { AgentGlyph(kind: kind, size: 14) }
                        Text(step.model ?? kind?.displayName ?? agent)
                            .font(.system(size: 12))
                            .foregroundStyle(AskStyle.secondary)
                            .lineLimit(1)
                    }
                    .padding(.leading, 6)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            if let brief = step.brief {
                ReplyBlocks(blocks: ReplyBlock.make(brief))
            } else {
                Text("No brief from the lead: the step's title and folders are its task.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(AskStyle.secondary)
            }
            Text(step.note)
                .font(.system(size: 11.5))
                .foregroundStyle(AskStyle.tertiary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MissionCardStyle.table, in: .rect(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(current ? MissionCardStyle.changed.opacity(0.7) : MissionCardStyle.tableHairline, lineWidth: 1)
        }
        .animation(AskStyle.motion(reduceMotion), value: current)
    }

    private var missing: some View {
        Text("Coral couldn't read this plan.")
            .font(.system(size: 13))
            .foregroundStyle(AskStyle.secondary)
            .padding(28)
    }

    // MARK: Edit

    private var editor: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextEditor(text: $draft)
                .font(.system(size: 13, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(MissionCardStyle.table, in: .rect(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(MissionCardStyle.tableHairline, lineWidth: 1)
                }
                .accessibilityLabel("Plan Markdown")
            Text(problem ?? "Step cards come from the plan's steps: change those with Edit on the card. The lead hears what you change here.")
                .font(.system(size: 11.5))
                .foregroundStyle(problem == nil ? AskStyle.tertiary : Theme.failure)
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 20)
        .transition(.opacity)
    }

    private func startEdit() {
        guard let document else { return }
        draft = document.markdown
        problem = nil
        withAnimation(AskStyle.motion(reduceMotion)) { editing = true }
    }

    private func cancelEdit() {
        problem = nil
        withAnimation(AskStyle.motion(reduceMotion)) { editing = false }
    }

    private func saveEdit() {
        guard let document else { return }
        guard sample == nil else { return cancelEdit() }
        if let words = AgentActs.shared.savePlanEdit(mission, old: document.markdown, new: draft) {
            problem = words
            return
        }
        problem = nil
        load()
        saved = "Saved · the lead heard what you changed"
        withAnimation(AskStyle.motion(reduceMotion)) { editing = false }
    }

    // MARK: Save to repo and Export

    private func saveToRepo() {
        guard let document, sample == nil else { return }
        switch AgentActs.shared.savePlanToRepo(mission, document: document) {
        case .saved(let path): saved = "Saved to \(path) · not committed"
        case .failed(let words): problem = words
        }
    }

    private func export() {
        guard let document else { return }
        Task { await export(document) }
    }

    private func export(_ document: MissionPlanDocument) async {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = String(MissionPlanDocument.repoPath(title: document.title, taken: [])
            .dropFirst("docs/plans/".count))
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.canCreateDirectories = true
        guard await TrustSheets.run(panel, on: NSApp.keyWindow) == .OK, let url = panel.url else { return }
        do {
            try Data(MissionTools.withoutSecrets(document.exported).utf8).write(to: url, options: .atomic)
            saved = "Exported \(url.lastPathComponent)"
        } catch {
            problem = "Coral couldn't write \(url.lastPathComponent)"
        }
    }
}

private struct SectionTops: PreferenceKey {
    static let defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue()) { $1 }
    }
}
#endif
