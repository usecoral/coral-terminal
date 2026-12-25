import AppKit
import CoralKit
import SwiftUI

extension EnvironmentValues {
    /// The width the chat's column gives a block. Set by the Chat face from its own width, and narrowed for
    /// blocks inside a list, so wide blocks know when to shrink or scroll without measuring themselves.
    @Entry var chatColumnWidth: CGFloat = 564
    /// Drawn for a picture (`ImageRenderer`): scroll views can't be drawn there, so wide blocks are clipped.
    @Entry var chatStaticRender = false
    /// Whether a link in the text can be pressed. Off in what a Part draws: selectable text opens a link by
    /// itself, past the window's `openURL`, so there the link is drawn as plain words.
    @Entry var chatLinks = true
}

/// A reply's blocks (`ReplyBlock`): paragraphs, headings, lists with hanging markers, tables as a real grid, and
/// code by kind (text, drawing, columns, diff). Every agent's replies look the same.
struct ReplyBlocks: View {
    let blocks: [ReplyBlock]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { i, block in
                view(block, at: i)
                    .readingDirection(Self.direction(of: block))
                    .padding(.top, i == 0 ? 0 : Self.gap(after: blocks[i - 1], before: block))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Which way a block lays out: right to left when its text reads that way (a list by its first item, a
    /// table by its header), left to right for code (drawings, diffs and code keep their columns), and nil for
    /// the rest, which keeps the reply's own direction.
    nonisolated static func direction(of block: ReplyBlock) -> LayoutDirection? {
        let text: String
        switch block {
        case .paragraph(let s), .heading(let s): text = s
        case .list(let items): text = items.first?.text ?? ""
        case .table(let table): text = table.header.joined(separator: " ")
        // A card keeps its head in place and turns its own text.
        case .code, .draft: return .leftToRight
        }
        return TextDirection.isRightToLeft(text) ? .rightToLeft : nil
    }

    private static func gap(after previous: ReplyBlock, before next: ReplyBlock) -> CGFloat {
        if case .heading = next { return 18 }
        if case .heading = previous { return 6 }
        return 12
    }

    @ViewBuilder private func view(_ block: ReplyBlock, at index: Int) -> some View {
        switch block {
        case .paragraph(let s):
            ReplyText(s)
        case .heading(let s):
            ReplyText(s, weight: .semibold)
                .accessibilityAddTraits(.isHeader)
        case .list(let items):
            ReplyList(items: items)
        case .table(let table):
            ReplyTable(table: table)
        case .code(let code):
            CodeBlockView(code: code)
        case .draft(let draft):
            DraftCard(original: draft, index: index)
        }
    }
}

/// Inline markdown at the chat's reading size: 15 on a 24 line.
struct ReplyText: View {
    let text: String
    var weight: Font.Weight = .regular
    @Environment(\.layoutDirection) private var direction
    @Environment(\.chatLinks) private var links

    init(_ text: String, weight: Font.Weight = .regular) {
        self.text = text
        self.weight = weight
    }

    var body: some View {
        LinkedText(TextDirection.markdown(text, in: direction, links: links))
            .font(.system(size: 15, weight: weight))
            .lineSpacing(TypeScale.chatLineSpacing)
            .foregroundStyle(Theme.reply)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// Ported from app/Coral/Island/DoneMessage.swift (MessageBlocks' list).
/// A list with hanging markers: the text wraps under itself, nested levels step in 16, an item's command sits
/// under its text.
struct ReplyList: View {
    let items: [AgentReply.Item]
    @Environment(\.chatColumnWidth) private var width

    var body: some View {
        // Numbers need a wider column than bullets.
        let column: CGFloat = items.allSatisfy { $0.marker == "•" } ? 16 : 24
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                let indent = CGFloat(item.level) * 16
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text(item.marker)
                        .font(TypeScale.chatBody)
                        .monospacedDigit()
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: column, alignment: .leading)
                    VStack(alignment: .leading, spacing: 8) {
                        ReplyText(item.text)
                        if let code = item.code {
                            CodeBlock(text: code, width: max(120, width - indent - column))
                        }
                    }
                }
                .padding(.leading, indent)
            }
        }
    }
}

// MARK: Tables

// Ported from app/Coral/Island/DoneMessage.swift (MessageTable).
/// A markdown table as a grid: the header 13 semibold on a soft fill, rows 13, hairlines between rows, in a
/// rounded border. Columns keep their natural width when the table fits the column; otherwise wide columns
/// wrap, down to a floor, and past that the table scrolls sideways (only the table, never the page).
struct ReplyTable: View {
    let table: AgentReply.Table
    @Environment(\.chatColumnWidth) private var width
    @Environment(\.chatStaticRender) private var isStatic
    @Environment(\.layoutDirection) private var direction
    @Environment(\.chatLinks) private var links

    var body: some View {
        let rows = [table.header] + table.rows
        let grid = TableLayout(columns: table.header.count, rows: rows.count, available: width) {
            ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                    LinkedText(TextDirection.markdown(cell, in: direction, links: links))
                        .font(.system(size: 13, weight: r == 0 ? .semibold : .regular))
                        .foregroundStyle(r == 0 ? Theme.textSecondary : Theme.textPrimary)
                        .lineSpacing(2)
                        .padding(.vertical, 7)
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(r == 0 ? Theme.overlay(0.04) : .clear)
                }
            }
            ForEach(1..<max(rows.count, 1), id: \.self) { _ in
                Rectangle().fill(Theme.hairline(0.09))
            }
        }
        .clipShape(.rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline(0.09), lineWidth: 1))
        .accessibilityElement(children: .contain)

        if isStatic {
            grid.frame(width: width, alignment: .leading).clipped()
        } else {
            ScrollView(.horizontal) { grid.padding(.vertical, 1) }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// Ported from app/Coral/Island/DoneMessage.swift (TableLayout).
/// Lays out `rows` × `columns` cells (row by row), then `rows - 1` hairlines. Widths come from `available`, not
/// the proposal, so the table lays out the same inside a sideways scroll view: natural widths when they fit;
/// else each column keeps its natural width up to an equal share and wide ones share the rest, never below
/// `floor`. When even the floors don't fit, the table is wider than `available` and its scroll view scrolls.
struct TableLayout: Layout {
    let columns: Int
    let rows: Int
    let available: CGFloat
    static let floor: CGFloat = 96

    func widths(natural: [CGFloat]) -> [CGFloat] {
        guard natural.reduce(0, +) > available else { return natural }
        var out = natural
        var open = Set(0..<columns)
        var left = available
        while !open.isEmpty {
            let share = left / CGFloat(open.count)
            let narrow = open.filter { natural[$0] <= share }
            if narrow.isEmpty {
                for c in open { out[c] = max(share, min(natural[c], Self.floor)) }
                break
            }
            for c in narrow { out[c] = natural[c]; left -= natural[c]; open.remove(c) }
        }
        return out
    }

    private func widths(_ cells: LayoutSubviews.SubSequence) -> [CGFloat] {
        var natural = Array(repeating: CGFloat(0), count: columns)
        for (i, cell) in cells.enumerated() {
            natural[i % columns] = max(natural[i % columns], cell.sizeThatFits(.unspecified).width.rounded(.up))
        }
        return widths(natural: natural)
    }

    private func heights(_ cells: LayoutSubviews.SubSequence, _ widths: [CGFloat]) -> [CGFloat] {
        var out = Array(repeating: CGFloat(0), count: rows)
        for (i, cell) in cells.enumerated() {
            let h = cell.sizeThatFits(ProposedViewSize(width: widths[i % columns], height: nil)).height
            out[i / columns] = max(out[i / columns], h)
        }
        return out
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard columns > 0 else { return .zero }
        let cells = subviews.prefix(rows * columns)
        let w = widths(cells)
        return CGSize(width: w.reduce(0, +), height: heights(cells, w).reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard columns > 0 else { return }
        let cells = subviews.prefix(rows * columns)
        let w = widths(cells)
        let h = heights(cells, w)
        let total = w.reduce(0, +)
        var y = bounds.minY
        for r in 0..<rows {
            var x = bounds.minX
            for c in 0..<columns {
                subviews[r * columns + c].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                                                 proposal: ProposedViewSize(width: w[c], height: h[r]))
                x += w[c]
            }
            y += h[r]
            if r < rows - 1, rows * columns + r < subviews.count {
                subviews[rows * columns + r].place(at: CGPoint(x: bounds.minX, y: y - 0.5), anchor: .topLeading,
                                                   proposal: ProposedViewSize(width: total, height: 1))
            }
        }
    }
}

// MARK: Code

/// A code block (screen 11). Text wraps in a box with Copy, in syntax colors, numbered from 2 lines; a block that is
/// a file the agent wrote names it and can Open it, a shell block can Run in shell. A drawing never wraps (12 down to
/// 9 pt to fit, then it scrolls sideways); columns become small cards side by side; a diff colors its lines and names
/// the file.
struct CodeBlockView: View {
    let code: CodeContent
    @Environment(\.chatColumnWidth) private var width
    @Environment(\.chatStaticRender) private var isStatic
    @Environment(\.codeActions) private var actions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The fold arrow hid the code.
    @State private var collapsed = false
    /// A long block shows all its lines.
    @State private var expanded = false

    private static let inset: CGFloat = 14

    var body: some View {
        // Code keeps its columns in a right-to-left reply too (inside a list item, say).
        content.environment(\.layoutDirection, .leftToRight)
    }

    @ViewBuilder private var content: some View {
        switch code.kind {
        case .columns(let columns, let flows):
            CodeColumns(columns: columns, flows: flows)
        case .text:
            box {
                // Folded, a long block draws only its first lines: the rest is never laid out.
                let folded = long && !expanded
                let shown = folded ? Array(code.lines.prefix(CodeContent.foldedLines)) : code.lines
                HStack(alignment: .top, spacing: 12) {
                    if numbered {
                        Text(shown.indices.map { String($0 + 1) }.joined(separator: "\n"))
                            .font(TypeScale.mono(TypeScale.codeSize))
                            .lineSpacing(TypeScale.codeLineSpacing)
                            .foregroundStyle(Theme.textTertiary)
                            .multilineTextAlignment(.trailing)
                            .fixedSize()
                            .accessibilityHidden(true)
                    }
                    // Long lines wrap, which would push the numbers out of step: numbered blocks keep their lines.
                    Text((folded ? code.foldedColored : nil) ?? code.colored
                         ?? AttributedString(folded ? shown.joined(separator: "\n") : code.display))
                        .font(TypeScale.mono(TypeScale.codeSize))
                        .lineSpacing(TypeScale.codeLineSpacing)
                        .fixedSize(horizontal: numbered, vertical: true)
                        .frame(maxWidth: numbered ? nil : .infinity, alignment: .leading)
                }
                .padding(.horizontal, Self.inset)
                .modifier(SidewaysIfWide(on: numbered, width: width))
            }
        case .drawing:
            let fit = CodeContent.drawingFit(code.display, width: width - Self.inset * 2, start: TypeScale.codeSize)
            box {
                if DrawingGrid.usesGrid(code.display) {
                    scrollsOrClips(DrawingGrid(text: code.display, size: fit.size).foregroundStyle(Theme.textPrimary)
                        .padding(.horizontal, Self.inset), scrolls: fit.scrolls)
                } else {
                    // No extra line gap: box-drawing strokes must meet from line to line.
                    wide(Text(code.display).font(TypeScale.mono(fit.size)), scrolls: fit.scrolls, lineSpacing: 0)
                }
            }
        case .diff:
            let longest = code.lines.map(\.count).max() ?? 0
            let scrolls = CGFloat(longest) * CodeContent.advance(TypeScale.codeSize) > width - Self.inset * 2
            box {
                wide(Text(diffText).font(TypeScale.mono(TypeScale.codeSize)), scrolls: scrolls)
            }
        }
    }

    /// Numbers down the left from 2 lines of plain code, as the file shows them in an editor. A static render (an
    /// image, the island's copy) can't scroll, so its long lines wrap there and go unnumbered.
    private var numbered: Bool { code.kind == .text && code.lines.count > 1 && !isStatic }

    /// The written file this block is, when the session knows one.
    private var file: String? { actions?.file(code) }

    /// "migrations/0042_bench_runs.sql · 7 lines", "sql · 7 lines", "bash"; a diff's own label.
    private var label: String? {
        guard code.kind == .text else { return code.label }
        if file == nil, actions?.sql != nil, code.opensInSQLEditor { return SQLBlockOverlay.words(code.text) }
        let name = file.map(Self.shortPath) ?? code.language
        guard let name else { return numbered ? "\(code.lines.count) lines" : nil }
        return numbered ? "\(name) · \(code.lines.count) lines" : name
    }

    private var long: Bool { !isStatic && code.lines.count > CodeContent.longLines && code.kind != .drawing }

    /// The fold arrow at the head's start: hides the code, leaving the head.
    private var foldButton: some View {
        Button {
            withAnimation(reduceMotion ? nil : Motion.standard) { collapsed.toggle() }
        } label: {
            Icon(.arrowRight, .caption, .bold)
                .foregroundStyle(Theme.textTertiary)
                .rotationEffect(.degrees(collapsed ? 0 : 90))
                .frame(width: 18, height: 18)
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .tip(collapsed ? "Show the code" : "Hide the code")
        .accessibilityLabel(collapsed ? "Show the code" : "Hide the code")
    }

    /// A long block's body: its first lines, faded at the bottom, and "Show all N lines" / "Show less".
    @ViewBuilder private func folding(_ body: some View) -> some View {
        if long {
            VStack(alignment: .leading, spacing: 6) {
                body
                    .mask {
                        LinearGradient(stops: expanded ? [.init(color: Theme.mask, location: 1)]
                                                       : [.init(color: Theme.mask, location: 0.7),
                                                          .init(color: .clear, location: 1)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                Button {
                    withAnimation(reduceMotion ? nil : Motion.standard) { expanded.toggle() }
                } label: {
                    Text(expanded ? "Show less" : "Show all \(code.lines.count) lines")
                        .font(TypeScale.chip)
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.overlay(0.05), in: .rect(cornerRadius: 5))
                        .contentShape(.rect)
                }
                .buttonStyle(PressStyle())
                .padding(.leading, Self.inset - 6)
            }
        } else {
            body
        }
    }

    /// The last two parts of a path, as the steps show files.
    static func shortPath(_ path: String) -> String {
        path.split(separator: "/").suffix(2).joined(separator: "/")
    }

    private var copyButton: CopyButton {
        let file = file
        let code = code
        return CopyButton(text: code.text, copyText: { CodeFiles.copyText(code.text, file: file) },
                          copied: actions.map { actions in { actions.copied(code.lineCount) } })
    }

    /// The head (label, Copy, Open, Run in shell) over the body, on the code fill. Plain text with no label keeps
    /// Copy in its top right corner instead, with the text kept clear of it.
    @ViewBuilder private func box(@ViewBuilder content: () -> some View) -> some View {
        if label == nil, code.kind == .text, !(code.runsInShell && actions != nil) {
            content()
                .padding(.trailing, 44)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .topTrailing) {
                    copyButton.padding(.top, 8).padding(.trailing, 8)
                }
                .background(Theme.overlay(0.04), in: .rect(cornerRadius: 10))
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    if !isStatic { foldButton.padding(.leading, -6) }
                    if let label {
                        Text(label)
                            .font(TypeScale.small)
                            .foregroundStyle(Theme.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    copyButton
                    if let actions, let file {
                        CodeButton(title: actions.isFileShown(file) ? "On the right" : "Open",
                                   tip: "Show \(Self.shortPath(file)) on the right") { actions.showFile(file) }
                    }
                    if let sql = actions?.sql, code.opensInSQLEditor {
                        if file == nil {
                            CodeButton(title: "Open", tip: "In the SQL editor on the right, not run") { sql.open(code.text) }
                        }
                        SQLRunButton(sql: code.text, actions: sql, height: 22)
                    }
                    if let actions, code.runsInShell {
                        let command = code.shellCommand
                        CodeButton(title: "Run in shell", tip: "Type it into a new Terminal, not run") {
                            actions.runInShell(command)
                        }
                    }
                }
                .padding(.leading, Self.inset)
                .padding(.trailing, 8)
                .padding(.vertical, 6)
                if !collapsed {
                    folding(content())
                        .padding(.bottom, 12)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .clipped()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.overlay(0.04), in: .rect(cornerRadius: 10))
        }
    }

    /// Text that must keep its line breaks: at its own width, scrolling sideways when wider than the box.
    @ViewBuilder private func wide(_ text: Text, scrolls: Bool,
                                   lineSpacing: CGFloat = TypeScale.codeLineSpacing) -> some View {
        scrollsOrClips(text
            .lineSpacing(lineSpacing)
            .foregroundStyle(Theme.textPrimary)
            .fixedSize()
            .padding(.horizontal, Self.inset), scrolls: scrolls)
    }

    @ViewBuilder private func scrollsOrClips(_ set: some View, scrolls: Bool) -> some View {
        if scrolls && !isStatic {
            ScrollView(.horizontal) { set }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        } else {
            // Never wider than the column: a frame with no upper bound would take the text's own width.
            set.frame(width: width, alignment: .leading).clipped()
        }
    }

    /// The diff's lines: "+" green, "-" red, the rest as is.
    private var diffText: AttributedString {
        var out = AttributedString()
        let lines = code.lines
        for (i, line) in lines.enumerated() {
            var piece = AttributedString(String(line) + (i < lines.count - 1 ? "\n" : ""))
            if line.hasPrefix("+"), !line.hasPrefix("+++") {
                piece.foregroundColor = Theme.diffAdded
            } else if line.hasPrefix("-"), !line.hasPrefix("---") {
                piece.foregroundColor = Theme.diffRemoved
            } else if line.hasPrefix("@@") || line.hasPrefix("+++") || line.hasPrefix("---") {
                piece.foregroundColor = Theme.textTertiary
            }
            out += piece
        }
        return out
    }
}

/// A column diagram (`CodeDiagram.columns`) as small cards side by side, with "→" between them when the
/// drawing had arrows. Too many to fit: they keep a readable width and scroll sideways.
private struct CodeColumns: View {
    let columns: [CodeDiagram.Column]
    let flows: Bool
    @Environment(\.chatColumnWidth) private var width
    @Environment(\.chatStaticRender) private var isStatic
    @Environment(\.chatLinks) private var links

    private static let minCard: CGFloat = 132

    var body: some View {
        let arrows = flows ? CGFloat(columns.count - 1) * 22 : CGFloat(columns.count - 1) * 8
        let fits = CGFloat(columns.count) * Self.minCard + arrows <= width
        let row = HStack(alignment: .top, spacing: 8) {
            ForEach(Array(columns.enumerated()), id: \.offset) { i, column in
                if i > 0, flows {
                    Text("→")
                        .font(TypeScale.body)
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.top, 10)
                }
                card(column)
                    .frame(width: fits ? nil : Self.minCard + 28)
                    .frame(maxWidth: fits ? .infinity : nil, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .fixedSize(horizontal: !fits, vertical: true)
        if fits {
            row.frame(maxWidth: .infinity, alignment: .leading)
        } else if isStatic {
            row.frame(width: width, alignment: .leading).clipped()
        } else {
            ScrollView(.horizontal) { row }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }
    }

    private func card(_ column: CodeDiagram.Column) -> some View {
        let direction = TextDirection.layout(column.title)
        return VStack(alignment: .leading, spacing: 4) {
            LinkedText(TextDirection.markdown(column.title, in: direction, links: links))
                .font(TypeScale.chip)
                .foregroundStyle(Theme.textSecondary)
            ForEach(Array(column.items.enumerated()), id: \.offset) { _, item in
                LinkedText(TextDirection.markdown(item, in: direction, links: links))
                    .font(TypeScale.body)
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .readingDirection(direction == .rightToLeft ? direction : nil)
        .background(Theme.overlay(0.04), in: .rect(cornerRadius: 10))
    }
}

/// A numbered block too wide for the column scrolls sideways instead of wrapping.
private struct SidewaysIfWide: ViewModifier {
    let on: Bool
    let width: CGFloat

    func body(content: Content) -> some View {
        if on {
            ScrollView(.horizontal) { content.frame(minWidth: width, alignment: .leading) }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        } else {
            content
        }
    }
}

/// A small text button in a code block's head: "Open", "Run in shell".
struct CodeButton: View {
    let title: String
    let tip: String
    let action: () -> Void
    @State private var hovering = false

    init(title: String, tip: String, action: @escaping () -> Void) {
        self.title = title
        self.tip = tip
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(TypeScale.chip)
                .foregroundStyle(hovering ? Theme.textPrimary : Theme.textSecondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(hovering ? Theme.overlay(0.06) : .clear, in: .rect(cornerRadius: 5))
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .tip(tip)
    }
}

// Ported from app/Coral/Island/DoneMessage.swift (CopyableCode's button).
/// "Copy" at the top right of a code block. Copies the code exactly as written, then reads "Copied" for a
/// moment. `copyText` gives what goes on the clipboard when it differs from `text` (a written file's own bytes);
/// `copied` runs after (the window's toast).
struct CopyButton: View {
    let text: String
    var copyText: (() -> String)?
    var copied: (() -> Void)?
    var tip = "Copy the code"
    @State private var done = false
    @State private var hovering = false

    init(text: String, copyText: (() -> String)? = nil, copied: (() -> Void)? = nil, tip: String = "Copy the code") {
        self.text = text
        self.copyText = copyText
        self.copied = copied
        self.tip = tip
    }

    var body: some View {
        Button(action: copy) {
            Text(done ? "Copied" : "Copy")
                .font(TypeScale.chip)
                .foregroundStyle(done ? Theme.done : hovering ? Theme.textPrimary : Theme.textSecondary)
                .contentTransition(.opacity)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(hovering ? Theme.overlay(0.06) : .clear, in: .rect(cornerRadius: 5))
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .tip(tip)
    }

    private func copy() {
        Clipboard.copy(copyText?() ?? text)
        copied?()
        withAnimation(Motion.standard) { done = true }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            withAnimation(Motion.standard) { done = false }
        }
    }
}
