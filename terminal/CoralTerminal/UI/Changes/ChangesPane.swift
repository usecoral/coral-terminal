import AppKit
import SwiftUI

/// The changes pane (Figma "Changes view · options", A in detail): a toolbar (scope, counts, tests, Unified |
/// Split, more, close), then the files column beside the diff of the open file. The same view sits beside the
/// chat (A), takes the canvas (B), or fills its own window (C).
struct ChangesPane: View {
    let state: ChangesState
    let tab: TabItem
    /// In its own window: no "Open in a window", and × closes the window.
    var inWindow = false
    let onClose: () -> Void
    var onPopOut: (() -> Void)?

    static let filesWidth: CGFloat = 210

    var body: some View {
        VStack(spacing: 0) {
            ChangesToolbar(state: state, inWindow: inWindow, onClose: onClose, onPopOut: onPopOut)
            Rectangle().fill(Theme.canvasHairline).frame(height: 1)
            HStack(spacing: 0) {
                FilesColumn(state: state)
                    .frame(width: Self.filesWidth)
                    .background(Theme.paneSide)
                Rectangle().fill(Theme.canvasHairline).frame(width: 1)
                DiffColumn(state: state, working: tab.status == .working)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.canvas)
    }
}

// MARK: Toolbar

/// "This turn ▾  2 files  +47 −12  ✓ 41 passed after these changes   Unified | Split  ⋯  ×".
private struct ChangesToolbar: View {
    let state: ChangesState
    let inWindow: Bool
    let onClose: () -> Void
    let onPopOut: (() -> Void)?

    var body: some View {
        let set = state.session.current
        HStack(spacing: 10) {
            ScopeMenu(state: state)
            HStack(spacing: 8) {
                Text(set.fileCount)
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textSecondary)
                CountsText(added: set.added, removed: set.removed, font: TypeScale.chip)
            }
            .fixedSize()
            .contentTransition(.numericText())
            if let tests = set.tests {
                ViewThatFits(in: .horizontal) {
                    TestsChip(text: tests)
                    TestsChip(text: tests.components(separatedBy: " after ").first ?? tests)
                    Color.clear.frame(width: 0, height: 0)
                }
                .transition(.opacity)
            }
            Spacer(minLength: 8)
            if state.undoTurn != nil, state.session.scope == .thisTurn, !set.files.isEmpty {
                UndoTurnButton(state: state)
                    .transition(.opacity)
            }
            LayoutSwitch(state: state)
            MoreMenu(state: state, inWindow: inWindow, onPopOut: onPopOut)
            GlyphButton(glyph: "×", help: inWindow ? "Close" : "Close changes", action: onClose)
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .frame(height: 46)
    }
}

/// "+47 −12" in green and red; "0" when nothing is left.
struct CountsText: View {
    let added: Int
    let removed: Int
    var font: Font = TypeScale.small

    var body: some View {
        HStack(spacing: 5) {
            if added > 0 { Text("+\(added)").foregroundStyle(Theme.diffAdded) }
            if removed > 0 { Text("\u{2212}\(removed)").foregroundStyle(Theme.diffRemoved) }
            if added == 0 && removed == 0 { Text("0").foregroundStyle(Theme.textTertiary) }
        }
        .font(font)
        .monospacedDigit()
        .fixedSize()
    }
}

/// "✓ 41 passed after these changes" on a soft green.
private struct TestsChip: View {
    let text: String

    var body: some View {
        HStack(spacing: 5) {
            Icon(.tick, size: 12, lineWidth: 2)
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(Theme.diffAdded)
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(Theme.diffAddedFill, in: .rect(cornerRadius: 7))
        .fixedSize()
    }
}

/// "This turn ▾": a native menu of the four scopes, each with its files and counts; a scope with no changes
/// set is greyed.
private struct ScopeMenu: View {
    let state: ChangesState

    @State private var hovering = false
    @Environment(\.changesStaticRender) private var staticRender

    var body: some View {
        if staticRender {
            label
        } else {
            Menu {
                ForEach(ChangeScope.allCases, id: \.self) { scope in
                    let set = state.session.sets[scope]
                    Toggle(isOn: Binding(get: { state.session.scope == scope },
                                         set: { _ in state.setScope(scope) })) {
                        Text(set.map { "\(scope.title)  ·  \($0.fileCount) · \($0.counts)" } ?? scope.title)
                    }
                    .disabled(set == nil)
                }
            } label: {
                label
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .onHover { over in withAnimation(Motion.hover) { hovering = over } }
            .tip("What to compare")
        }
    }

    private var label: some View {
        HStack(spacing: 5) {
            Text(state.session.scope.title)
                .font(TypeScale.button)
                .foregroundStyle(Theme.textPrimary)
                .contentTransition(.opacity)
            Text("▾")
                .font(.system(size: 10))
                .foregroundStyle(Theme.textTertiary)
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(hovering ? Theme.overlay(0.06) : .clear, in: .rect(cornerRadius: 8))
        .contentShape(.rect)
        .fixedSize()
    }
}

/// Unified | Split: a small segmented control with the selected side lifted.
private struct LayoutSwitch: View {
    let state: ChangesState

    @Namespace private var lift
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            segment("Unified", .unified)
            segment("Split", .split)
        }
        .padding(2)
        .background(Theme.overlay(0.05), in: .rect(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.hairline(0.05), lineWidth: 1))
        .fixedSize()
    }

    private func segment(_ title: String, _ layout: ChangesLayout) -> some View {
        let on = state.layout == layout
        return Button { state.setLayout(layout) } label: {
            Text(title)
                .font(.system(size: 12, weight: on ? .semibold : .medium))
                .foregroundStyle(on ? Theme.textPrimary : Theme.textSecondary)
                .padding(.horizontal, 9)
                .frame(height: 22)
                .background {
                    if on {
                        SelectedBackground(cornerRadius: 7)
                            .matched("lift", in: lift, enabled: !reduceMotion)
                    }
                }
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// "⋯": Open in a window ⌥⇧D, Ask the agent to review.
private struct MoreMenu: View {
    let state: ChangesState
    let inWindow: Bool
    let onPopOut: (() -> Void)?

    @Environment(\.changesStaticRender) private var staticRender

    var body: some View {
        if staticRender {
            GlyphButton(glyph: "⋯", help: "More") {}
        } else {
            Menu {
                if !inWindow, let onPopOut {
                    Button("Open in a window") { onPopOut() }
                        .keyboardShortcut("d", modifiers: [.option, .shift])
                }
                Button("Ask \(state.agentName) to review") {
                    state.toast(Toast(text: "Not in this build yet"), nil)
                }
            } label: {
                GlyphLabel(glyph: "⋯")
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .tip("More")
        }
    }
}

/// A text glyph as a 26 pt icon button ("×", "⋯"): the app's icons are Hugeicons, and these two are plain type.
struct GlyphButton: View {
    let glyph: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { GlyphLabel(glyph: glyph) }
            .buttonStyle(PressStyle())
            .tip(help)
    }
}

struct GlyphLabel: View {
    let glyph: String

    @State private var hovering = false

    var body: some View {
        Text(glyph)
            .font(.system(size: 16, weight: .regular))
            .foregroundStyle(hovering ? Theme.textSecondary : Theme.textTertiary)
            .frame(width: IconButton.frameSize, height: IconButton.frameSize)
            .background(hovering ? Theme.overlay(0.06) : .clear, in: .rect(cornerRadius: 7))
            .contentShape(.rect)
            .onHover { over in withAnimation(Motion.hover) { hovering = over } }
    }
}

// MARK: Files column

/// One row per file, then the folded ones (lockfiles, generated, binary, large), then the keys.
private struct FilesColumn: View {
    let state: ChangesState

    @Environment(\.changesStaticRender) private var staticRender

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if staticRender {
                list.frame(maxHeight: .infinity, alignment: .top).clipped()
            } else {
                ScrollView(.vertical) { list }
                    .scrollIndicators(.automatic)
            }
            KeyHints(canUndo: state.canUndo)
        }
    }

    private var list: some View {
        let files = state.session.current.files
        let open = files.filter { $0.fold == .none }
        let folded = files.filter { $0.fold != .none }
        let authors = state.session.scope == .uncommitted || state.session.scope == .branch
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(open) { file in
                FileRow(state: state, file: file, showsAuthors: authors)
                    .transition(.opacity)
            }
            if !folded.isEmpty {
                Text("Folded")
                    .font(TypeScale.section)
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.horizontal, 10)
                    .padding(.top, open.isEmpty ? 4 : 14)
                    .padding(.bottom, 4)
                ForEach(folded) { file in
                    FileRow(state: state, file: file, showsAuthors: authors)
                        .transition(.opacity)
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 8)
    }
}

/// "M  query.ts  ✓   +38 −12", with "2 new" or "Changed since you viewed" under it. In Everything not committed
/// and Branch, each writer's mark too.
private struct FileRow: View {
    let state: ChangesState
    let file: ChangedFile
    let showsAuthors: Bool

    @State private var hovering = false

    var body: some View {
        let session = state.session
        let selected = session.selectedPath == file.path
        let viewed = session.viewed.contains(file.path)
        let new = session.newHunks[file.path] ?? 0
        let changedSince = session.changedSinceViewed.contains(file.path)
        Button { state.select(file.path) } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(file.status.letter)
                        .font(TypeScale.mono(11, weight: .semibold))
                        .foregroundStyle(Self.color(file.status))
                        .frame(width: 11)
                    if showsAuthors, !file.authors.isEmpty {
                        HStack(spacing: 2) {
                            ForEach(Array(file.authors.prefix(3).enumerated()), id: \.offset) { _, author in
                                if let kind = author.kind {
                                    AgentIcon(kind: kind, size: 14)
                                } else {
                                    YouChip()
                                }
                            }
                        }
                    }
                    Text(file.name)
                        .font(TypeScale.mono(12))
                        .foregroundStyle(selected ? Theme.textPrimary : Theme.textStrong)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .layoutPriority(1)
                    if viewed {
                        Icon(.tick, size: 11, lineWidth: 2)
                            .foregroundStyle(Theme.diffAdded)
                            .transition(.scale.combined(with: .opacity))
                    }
                    Spacer(minLength: 4)
                    trailing
                }
                if new > 0 || changedSince {
                    HStack(spacing: 4) {
                        if new > 0 { Badge(text: "\(new) new", color: Theme.workingText, fill: Theme.noteWash) }
                        if changedSince {
                            Badge(text: "Changed since you viewed", color: Theme.needsText, fill: Theme.needsPill)
                        }
                    }
                    .padding(.leading, 17)
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 8).fill(Theme.overlay(0.07))
                } else if hovering {
                    RoundedRectangle(cornerRadius: 8).fill(Theme.overlay(0.035))
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .tip(file.path)
    }

    @ViewBuilder
    private var trailing: some View {
        if file.fold == .large, !state.isOpen(file) {
            SmallPill(title: "Show diff") { state.openFolded(file.path) }
        } else if case .binary = file.fold {
            Text("binary").font(TypeScale.small).foregroundStyle(Theme.textTertiary)
        } else {
            CountsText(added: file.added, removed: file.removed)
                .contentTransition(.numericText())
        }
    }

    static func color(_ status: ChangedFile.Status) -> Color {
        switch status {
        case .modified: Theme.needsText
        case .added: Theme.diffAdded
        case .deleted: Theme.diffRemoved
        case .moved: Theme.working
        }
    }
}

/// A small word on its own wash: "2 new", "Changed since you viewed".
private struct Badge: View {
    let text: String
    let color: Color
    let fill: Color

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .frame(height: 16)
            .background(fill, in: .rect(cornerRadius: 5))
            .fixedSize()
    }
}

/// A small text pill on a soft wash: "Show diff", "Open in editor", "Viewed V".
struct SmallPill: View {
    let title: String
    var key: String?
    var on = false
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if on {
                    Icon(.tick, size: 11, lineWidth: 2)
                        .foregroundStyle(Theme.diffAdded)
                        .transition(.scale.combined(with: .opacity))
                }
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(on ? Theme.diffAdded : Theme.textStrong)
                if let key {
                    Text(key)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(on ? Theme.diffAddedFill : Theme.overlay(hovering ? 0.08 : 0.05), in: .rect(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.hairline(0.05), lineWidth: 1))
            .contentShape(.rect)
            .fixedSize()
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
    }
}

/// The quiet keys at the bottom of the files column.
private struct KeyHints: View {
    let canUndo: Bool

    private static let hints = [("J K", "files"), ("N P", "changes"), ("C", "comment on a line"), ("U", "undo a change"),
                                ("V", "viewed"), ("esc", "back to chat")]

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Self.hints.filter { canUndo || $0.0 != "U" }, id: \.0) { key, what in
                HStack(spacing: 0) {
                    Text(key)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 32, alignment: .leading)
                    Text(what)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Rectangle().fill(Theme.canvasHairline).frame(height: 1) }
    }
}

// MARK: Diff column

/// The open file's header and diff, a live banner while the agent still writes, or what the scope or file
/// says instead (no changes, folded, binary).
private struct DiffColumn: View {
    let state: ChangesState
    let working: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            if working {
                LiveBanner(agent: state.agentName)
                    .transition(.opacity)
            }
            ZStack {
                if let file = state.session.selectedFile {
                    VStack(spacing: 0) {
                        FileHeader(state: state, file: file)
                        Rectangle().fill(Theme.canvasHairline).frame(height: 1)
                        fileBody(file)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .id(file.path)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 6)))
                } else {
                    EmptyScope(state: state)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .animation(Motion.standard, value: working)
    }

    @ViewBuilder
    private func fileBody(_ file: ChangedFile) -> some View {
        if case .binary(let sizes) = file.fold {
            FoldNote(title: "Binary file · \(sizes)")
        } else if file.fold == .unshown {
            FoldNote(title: "\((file.added + file.removed).formatted()) lines changed. Too large to show here.")
        } else if !state.isOpen(file) {
            switch file.fold {
            case .large:
                FoldNote(title: "\((file.added + file.removed).formatted()) lines changed.", action: "Show diff") {
                    state.openFolded(file.path)
                }
            case .lockfile:
                FoldNote(title: "\(file.name) is a lockfile, folded.", action: "Show diff") { state.openFolded(file.path) }
            default:
                FoldNote(title: "\(file.name) is generated, folded.", action: "Show diff") { state.openFolded(file.path) }
            }
        } else if file.hunks.isEmpty {
            FoldNote(title: "No changes left in this file")
        } else {
            DiffList(state: state, file: file)
        }
    }
}

/// "Codex 1 is still editing. The diff updates as it goes."
private struct LiveBanner: View {
    let agent: String

    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(Theme.working)
                .frame(width: 6, height: 6)
                .opacity(pulse ? 0.35 : 1)
            Text("\(agent) is still editing. The diff updates as it goes.")
                .font(TypeScale.small)
                .foregroundStyle(Theme.workingText)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background(Theme.diffHunkFill)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.canvasHairline).frame(height: 1) }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { pulse = true }
        }
    }
}

/// "src/search/query.ts   +38 −12      Viewed V   Open in editor".
private struct FileHeader: View {
    let state: ChangesState
    let file: ChangedFile

    var body: some View {
        let viewed = state.session.viewed.contains(file.path)
        HStack(spacing: 10) {
            Text(file.path)
                .font(TypeScale.mono(12, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .truncationMode(.head)
                .tip(file.path)
            if case .moved(let from) = file.status {
                Text("from \(from)")
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            CountsText(added: file.added, removed: file.removed, font: TypeScale.chip)
                .contentTransition(.numericText())
            Spacer(minLength: 8)
            SmallPill(title: "Viewed", key: "V", on: viewed) { state.toggleViewed(file.path) }
            SmallPill(title: "Open in editor") { state.toast(Toast(text: "Not in this build yet"), nil) }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
    }
}

/// What the diff column says instead of a diff, with its one action.
private struct FoldNote: View {
    let title: String
    var action: String?
    var run: () -> Void = {}

    var body: some View {
        VStack(spacing: 12) {
            Text(title)
                .font(TypeScale.body)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
            if let action { SmallPill(title: action, action: run) }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A scope with no files: "No changes this turn", and the way to everything not committed.
private struct EmptyScope: View {
    let state: ChangesState

    var body: some View {
        let scope = state.session.scope
        VStack(spacing: 12) {
            Text(scope == .thisTurn ? "No changes this turn" : "No changes")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            if scope != .uncommitted, state.session.sets[.uncommitted] != nil {
                SmallPill(title: "Show everything not committed") { state.setScope(.uncommitted) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: The diff

/// The open file's rows in a lazy stack that scrolls down, and sideways in Unified (long lines never wrap;
/// Split cuts them at each half's edge). The focused change has a coral bar on its left; N and P scroll it
/// into view.
private struct DiffList: View {
    let state: ChangesState
    let file: ChangedFile

    @State private var hovered: Int?
    @Environment(\.changesStaticRender) private var staticRender

    var body: some View {
        GeometryReader { proxy in
            let viewport = proxy.size.width
            let layout = state.layout
            let longest = DiffRow.longestLine(in: file)
            let width = Self.contentWidth(longest: longest, layout: layout, viewport: viewport)
            let rows = DiffRow.rows(for: file, layout: layout, session: state.session, draft: state.draft)
            if staticRender {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(rows.prefix(80)) { row in self.row(row, width: width, viewport: viewport) }
                }
                .frame(width: viewport, height: proxy.size.height, alignment: .topLeading)
                .clipped()
            } else {
                ScrollViewReader { reader in
                    ScrollView(layout == .unified ? [.vertical, .horizontal] : .vertical) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(rows) { row in
                                self.row(row, width: width, viewport: viewport)
                                    .transition(.opacity)
                            }
                        }
                        .padding(.bottom, 24)
                        .frame(width: width, alignment: .topLeading)
                    }
                    .onChange(of: state.scrollRequest) { scrollToFocus(reader, rows: rows) }
                    .onChange(of: state.draft?.line) { _, line in
                        guard line != nil else { return }
                        withAnimation(Motion.standard) { reader.scrollTo("comment", anchor: .center) }
                    }
                }
            }
        }
    }

    static func contentWidth(longest: Int, layout: ChangesLayout, viewport: CGFloat) -> CGFloat {
        let code = DiffMetrics.code(longest) + DiffMetrics.trailing
        switch layout {
        case .unified: return max(viewport, DiffMetrics.gutter * 2 + DiffMetrics.sign + code)
        case .split: return viewport
        }
    }

    private func scrollToFocus(_ reader: ScrollViewProxy, rows: [DiffRow]) {
        guard let focus = state.session.focused, focus.path == file.path,
              let header = rows.first(where: { $0.hunk?.index == focus.hunk }) else { return }
        withAnimation(Motion.standard) { reader.scrollTo(header.id, anchor: UnitPoint(x: 0, y: 0.15)) }
    }

    @ViewBuilder
    private func row(_ row: DiffRow, width: CGFloat, viewport: CGFloat) -> some View {
        let focused = row.hunk.map { $0.index == state.session.focused?.hunk && state.session.focused?.path == file.path }
            ?? false
        let flashing = row.hunk.map { state.flashing.contains($0.key) } ?? false
        content(row, width: width, viewport: viewport)
            .overlay {
                if flashing { Theme.working.opacity(0.14).allowsHitTesting(false) }
            }
            .overlay(alignment: .leading) {
                if focused { Rectangle().fill(Theme.coral).frame(width: 2) }
            }
            .onHover { inside in
                guard let key = row.hunk?.index else { return }
                withAnimation(Motion.hover) {
                    if inside { hovered = key } else if hovered == key { hovered = nil }
                }
            }
    }

    @ViewBuilder
    private func content(_ row: DiffRow, width: CGFloat, viewport: CGFloat) -> some View {
        let path = file.path
        switch row.kind {
        case .header(let hunk):
            let ref = ChangeRef(path: path, hunk: row.hunk?.index ?? 0)
            HunkHeaderRow(hunk: hunk, hovered: hovered == ref.hunk, viewport: viewport, width: width,
                          onUndo: state.canUndo ? { state.undo(ref) } : nil) {
                state.focus(ref)
                state.startComment()
            }
            .contentShape(.rect)
            .onTapGesture { state.focus(ref) }
        case .line(let line):
            DiffLineRow(line: line, commented: state.hasComment(path: path, line: line), width: width) {
                state.startComment(path: path, line: line)
            }
        case .pair(let pair):
            DiffPairRow(row: pair, commented: { state.hasComment(path: path, line: $0) }, width: width) {
                state.startComment(path: path, line: $0)
            }
        case .gap(let count, let segment):
            DiffGapRow(count: count, width: width) { state.openGap(path, segment: segment) }
        case .context(let line):
            switch state.layout {
            case .unified:
                DiffLineRow(line: line, commented: state.hasComment(path: path, line: line), width: width) {
                    state.startComment(path: path, line: line)
                }
            case .split:
                DiffPairRow(row: SplitRow(left: line, right: line),
                            commented: { state.hasComment(path: path, line: $0) }, width: width) {
                    state.startComment(path: path, line: $0)
                }
            }
        case .comment:
            CommentBox(state: state, viewport: viewport)
                .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
        }
    }
}
