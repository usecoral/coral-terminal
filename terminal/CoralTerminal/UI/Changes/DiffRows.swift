import AppKit
import SwiftUI

extension EnvironmentValues {
    /// Drawn for a picture (`ImageRenderer`): it can't draw scroll views, menus or text fields, so the changes
    /// view puts plain stacks and text in their place.
    @Entry var changesStaticRender = false
}

/// The diff's sizes: two number gutters, the sign column, then the code on a 20 pt line, never wrapped.
enum DiffMetrics {
    static let gutter: CGFloat = 34
    static let sign: CGFloat = 22
    static let rowHeight: CGFloat = 20
    static let headerHeight: CGFloat = 28
    static let gapHeight: CGFloat = 26
    static let codeSize: CGFloat = 12.5
    /// Room after the longest line, so it never sits on the edge.
    static let trailing: CGFloat = 24
    /// One character's advance in the code font (SF Mono 12.5).
    static let charWidth: CGFloat = {
        let font = NSFont.monospacedSystemFont(ofSize: codeSize, weight: .regular)
        return ("0" as NSString).size(withAttributes: [.font: font]).width
    }()

    /// The width a run of `chars` characters takes.
    static func code(_ chars: Int) -> CGFloat { CGFloat(chars) * charWidth }
}

// MARK: Rows

/// One row of the diff column. A file is flattened into rows (a hunk's header, then each of its lines) so a
/// 1,600-line file stays lazy and every row keeps its identity when a hunk above it is undone.
struct DiffRow: Identifiable {
    enum Kind {
        case header(Hunk)
        /// A unified line.
        case line(DiffLine)
        /// Before beside After.
        case pair(SplitRow)
        /// Folded unchanged lines: "↕ 64 unchanged lines".
        case gap(count: Int, segment: Int)
        /// A line of an opened gap.
        case context(DiffLine)
        /// The open comment box, under its line.
        case comment
    }

    /// The hunk a row belongs to: its place among the file's hunks and its identity (`ChangesState.key`).
    struct HunkTag: Equatable {
        var index: Int
        var key: Int
    }

    let id: String
    let kind: Kind
    var hunk: HunkTag?

    /// A file's rows in a layout, with the comment box under the line it is open on.
    static func rows(for file: ChangedFile, layout: ChangesLayout, session: ChangesSession,
                     draft: ChangesState.CommentDraft?) -> [DiffRow] {
        var out: [DiffRow] = []
        var seen: [String: Int] = [:]
        var hunkIndex = -1
        var draftLine = draft?.path == file.path ? draft?.line : nil

        /// Equal hunks (an agent writing the same thing twice) get their own ids.
        func unique(_ base: String) -> String {
            let n = seen[base, default: 0]
            seen[base] = n + 1
            return n == 0 ? base : "\(base)#\(n)"
        }
        func placeDraft(_ tag: HunkTag?, after lines: DiffLine?...) {
            guard let line = draftLine, lines.contains(line) else { return }
            out.append(DiffRow(id: "comment", kind: .comment, hunk: tag))
            draftLine = nil
        }

        for (s, segment) in file.segments.enumerated() {
            switch segment {
            case .hunk(let hunk):
                hunkIndex += 1
                let tag = HunkTag(index: hunkIndex, key: ChangesState.key(hunk))
                let base = unique("h\(tag.key)")
                out.append(DiffRow(id: base, kind: .header(hunk), hunk: tag))
                switch layout {
                case .unified:
                    for (i, line) in hunk.lines.enumerated() {
                        out.append(DiffRow(id: "\(base).\(i)", kind: .line(line), hunk: tag))
                        placeDraft(tag, after: line)
                    }
                case .split:
                    for (i, row) in hunk.splitRows.enumerated() {
                        out.append(DiffRow(id: "\(base).s\(i)", kind: .pair(row), hunk: tag))
                        placeDraft(tag, after: row.left, row.right)
                    }
                }
            case .gap(let lines):
                let base = unique("g\(lines.first?.old ?? 0)-\(lines.count)")
                if session.isGapOpen(file.path, segment: s) {
                    for (i, line) in lines.enumerated() {
                        out.append(DiffRow(id: "\(base).\(i)", kind: .context(line)))
                        placeDraft(nil, after: line)
                    }
                } else {
                    out.append(DiffRow(id: base, kind: .gap(count: lines.count, segment: s)))
                }
            }
        }
        return out
    }

    /// The widest line among a file's rows, in characters: sizes the sideways scroll.
    static func longestLine(in file: ChangedFile) -> Int {
        var longest = 0
        for segment in file.segments {
            switch segment {
            case .hunk(let hunk): for line in hunk.lines { longest = max(longest, DiffCode.displayCount(line.text)) }
            case .gap(let lines): for line in lines { longest = max(longest, DiffCode.displayCount(line.text)) }
            }
        }
        return longest
    }
}

// MARK: Code

/// A line's code: tabs as four spaces, the changed characters on a stronger tint.
enum DiffCode {
    static let tabWidth = 4

    static func displayCount(_ text: String) -> Int {
        text.reduce(0) { $0 + ($1 == "\t" ? tabWidth : 1) }
    }

    static func attributed(_ line: DiffLine) -> AttributedString {
        // Expand tabs, keeping where each original character lands so the highlights still fit.
        var shown = ""
        var starts: [Int] = []
        var at = 0
        for ch in line.text {
            starts.append(at)
            if ch == "\t" {
                shown += String(repeating: " ", count: tabWidth)
                at += tabWidth
            } else {
                shown.append(ch)
                at += 1
            }
        }
        starts.append(at)
        var out = AttributedString(shown)
        guard line.kind != .context, !line.changed.isEmpty else { return out }
        let word = line.kind == .added ? Theme.diffAddedWord : Theme.diffRemovedWord
        let count = line.text.count
        for range in line.changed {
            let lo = min(max(range.lowerBound, 0), count)
            let hi = min(max(range.upperBound, lo), count)
            guard lo < hi else { continue }
            let from = out.characters.index(out.startIndex, offsetBy: starts[lo])
            let to = out.characters.index(out.startIndex, offsetBy: starts[hi])
            out[from..<to].backgroundColor = word
        }
        return out
    }

    static func fill(_ kind: DiffLine.Kind) -> Color {
        switch kind {
        case .added: Theme.diffAddedFill
        case .removed: Theme.diffRemovedFill
        case .context: .clear
        }
    }

    static func sign(_ kind: DiffLine.Kind) -> (String, Color) {
        switch kind {
        case .added: ("+", Theme.diffAdded)
        case .removed: ("\u{2212}", Theme.diffRemoved)
        case .context: ("", .clear)
        }
    }
}

/// A line number in its gutter, right-aligned. A click opens the comment box on the line; a line with a
/// comment has its number in coral.
struct DiffGutter: View {
    let number: Int?
    var commented = false
    var onComment: (() -> Void)?

    var body: some View {
        Text(number.map(String.init) ?? "")
            .font(TypeScale.mono(11, weight: commented ? .semibold : .regular))
            .foregroundStyle(commented ? Theme.coralText : Theme.textTertiary)
            .monospacedDigit()
            .frame(width: DiffMetrics.gutter - 6, alignment: .trailing)
            .padding(.trailing, 6)
            .frame(height: DiffMetrics.rowHeight)
            .contentShape(.rect)
            .onTapGesture { onComment?() }
            .tip(onComment == nil ? "" : "Comment on this line")
    }
}

/// The + or − of a changed line. A line with a comment gets a small coral dot at the gutter's edge.
private struct DiffSign: View {
    let kind: DiffLine.Kind
    var dot = false

    var body: some View {
        let (sign, color) = DiffCode.sign(kind)
        Text(sign)
            .font(TypeScale.mono(DiffMetrics.codeSize, weight: .medium))
            .foregroundStyle(color)
            .frame(width: DiffMetrics.sign)
            .overlay(alignment: .leading) {
                if dot {
                    Circle().fill(Theme.coral).frame(width: 5, height: 5)
                        .transition(.scale.combined(with: .opacity))
                }
            }
    }
}

/// The code itself, on one line.
private struct DiffCodeText: View {
    let line: DiffLine

    var body: some View {
        Text(DiffCode.attributed(line))
            .font(TypeScale.mono(DiffMetrics.codeSize))
            .foregroundStyle(line.kind == .context ? Theme.textSecondary : Theme.textPrimary)
            .lineLimit(1)
            .fixedSize()
    }
}

/// A unified row: old number, new number, sign, code, on the line's tint.
struct DiffLineRow: View {
    let line: DiffLine
    let commented: Bool
    let width: CGFloat
    let onComment: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            DiffGutter(number: line.old, commented: commented && line.new == nil, onComment: onComment)
            DiffGutter(number: line.new, commented: commented && line.new != nil, onComment: onComment)
            DiffSign(kind: line.kind, dot: commented)
            DiffCodeText(line: line)
            Spacer(minLength: 0)
        }
        .frame(width: width, height: DiffMetrics.rowHeight, alignment: .leading)
        .background(DiffCode.fill(line.kind))
    }
}

/// A split row: Before on the left, After on the right, each with its own gutter, splitting the visible
/// width; a line longer than its half is cut at the edge, so After is always in view. A side with no line is
/// a quiet blank.
struct DiffPairRow: View {
    let row: SplitRow
    let commented: (DiffLine) -> Bool
    let width: CGFloat
    let onComment: (DiffLine) -> Void

    var body: some View {
        HStack(spacing: 0) {
            side(row.left, number: \.old)
            Rectangle().fill(Theme.canvasHairline).frame(width: 1)
            side(row.right, number: \.new)
        }
        .frame(width: width, height: DiffMetrics.rowHeight, alignment: .leading)
    }

    private func side(_ line: DiffLine?, number: KeyPath<DiffLine, Int?>) -> some View {
        HStack(spacing: 0) {
            if let line {
                DiffGutter(number: line[keyPath: number], commented: commented(line)) { onComment(line) }
                DiffSign(kind: line.kind, dot: commented(line))
                DiffCodeText(line: line)
            }
            Spacer(minLength: 0)
        }
        .frame(width: (width - 1) / 2, height: DiffMetrics.rowHeight, alignment: .leading)
        .background(line.map { DiffCode.fill($0.kind) } ?? Theme.overlay(0.025))
        .clipped()
    }
}

/// A hunk's header on a faint blue: "Line 40 · export async function search()", and at the right who wrote
/// it, when the scope has more than one writer. Hovering its hunk floats Undo and Comment at its top right.
struct HunkHeaderRow: View {
    let hunk: Hunk
    let hovered: Bool
    /// The visible width: the header's text and actions stay in view while the code scrolls sideways.
    let viewport: CGFloat
    let width: CGFloat
    /// Nil where a change can't be undone (a real tab's): the pill offers Comment alone.
    let onUndo: (() -> Void)?
    let onComment: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(hunk.header)
                .font(TypeScale.mono(11.5))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 12)
            if let author = hunk.author {
                AuthorLabel(author: author)
                    .opacity(hovered ? 0 : 1)
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 12)
        .frame(width: viewport, height: DiffMetrics.headerHeight)
        .overlay(alignment: .trailing) {
            if hovered {
                HunkActions(onUndo: onUndo, onComment: onComment)
                    .padding(.trailing, 8)
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .trailing)))
            }
        }
        .frame(width: width, alignment: .leading)
        .background(Theme.diffHunkFill)
    }
}

/// "Codex 3 · turn 2 · 4 min ago" with its mark, or "You".
struct AuthorLabel: View {
    let author: ChangeAuthor

    var body: some View {
        HStack(spacing: 6) {
            if let kind = author.kind {
                AgentIcon(kind: kind, size: 16)
            } else {
                YouChip()
            }
            Text([author.kind == nil ? nil : author.name, author.when].compactMap { $0 }.joined(separator: " · "))
                .font(TypeScale.small)
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
        }
        .fixedSize()
    }
}

/// "You": a change you made yourself, among the agents' marks.
struct YouChip: View {
    var body: some View {
        Text("You")
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 4)
            .frame(height: 14)
            .background(Theme.overlay(0.08), in: .rect(cornerRadius: 4))
            .fixedSize()
    }
}

/// The small pill over a hovered hunk: "Undo U" (when it can), "Comment C".
struct HunkActions: View {
    let onUndo: (() -> Void)?
    let onComment: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            if let onUndo { PillAction(title: "Undo", key: "U", action: onUndo) }
            PillAction(title: "Comment", key: "C", action: onComment)
        }
        .padding(2)
        .background(Theme.card, in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.cardHairline, lineWidth: 1))
        .shadow(color: Theme.cardShadow.opacity(0.6), radius: 6, y: 2)
    }
}

/// One action in a small pill: its name and key, filling in on hover.
struct PillAction: View {
    let title: String
    let key: String
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.textStrong)
                Text(key)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(hovering ? Theme.overlay(0.07) : .clear, in: .rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
    }
}

/// Folded unchanged lines: "↕ 64 unchanged lines". A click opens them in place.
struct DiffGapRow: View {
    let count: Int
    let width: CGFloat
    let onOpen: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 6) {
                Text("↕")
                Text(count == 1 ? "1 unchanged line" : "\(count.formatted()) unchanged lines")
            }
            .font(TypeScale.small)
            .foregroundStyle(hovering ? Theme.textSecondary : Theme.textTertiary)
            .padding(.leading, DiffMetrics.gutter * 2 + DiffMetrics.sign)
            .frame(width: width, height: DiffMetrics.gapHeight, alignment: .leading)
            .background(Theme.overlay(hovering ? 0.05 : 0.03))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .tip("Show these lines")
    }
}

/// The comment box under a line: a real text field with the keyboard, the coral border, and where it goes.
/// ↵ adds it, esc closes it.
struct CommentBox: View {
    @Bindable var state: ChangesState
    let viewport: CGFloat

    @FocusState private var focused: Bool
    @Environment(\.changesStaticRender) private var staticRender

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            field
            HStack(spacing: 8) {
                Text("Goes with your next message to \(state.agentName)")
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                CTButton("Cancel", key: "esc") { state.cancelComment() }
                CTButton("Add comment", key: "↵", style: .primary) { state.addComment() }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Theme.card, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.coral, lineWidth: 1.5))
        .shadow(color: Theme.cardShadow.opacity(0.5), radius: 8, y: 3)
        .frame(maxWidth: 620)
        .padding(.leading, DiffMetrics.gutter * 2 + DiffMetrics.sign - 6)
        .padding(.trailing, 12)
        .padding(.vertical, 8)
        .frame(width: viewport, alignment: .leading)
        .onAppear {
            // Next turn: the row joins the window first.
            DispatchQueue.main.async { focused = true }
        }
    }

    @ViewBuilder
    private var field: some View {
        let prompt = "Comment on line \(state.draft?.line.commentLine ?? 0)"
        if staticRender {
            Text(state.draftText.isEmpty ? prompt : state.draftText)
                .font(TypeScale.body)
                .foregroundStyle(state.draftText.isEmpty ? Theme.textTertiary : Theme.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            TextField(prompt, text: $state.draftText)
                .textFieldStyle(.plain)
                .font(TypeScale.body)
                .foregroundStyle(Theme.textPrimary)
                .focused($focused)
                .onSubmit { state.addComment() }
                .onExitCommand { state.cancelComment() }
        }
    }
}
