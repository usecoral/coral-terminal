import SwiftUI

/// One code block of a session, for All code (⇧⌘C).
struct AllCodeEntry: Identifiable, Equatable {
    /// The reply's id and the block's place in it.
    let id: String
    /// The reply it's in, for "show in chat".
    let itemID: String
    let code: CodeContent
    let at: Date?

    /// Every plain code block in the session's replies, newest first, those whose text or file matches `query`.
    static func list(_ items: [ChatItem], files: [String: String], query: String) -> [AllCodeEntry] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        var out: [AllCodeEntry] = []
        for item in items.reversed() where item.entry.kind == .reply {
            for (i, block) in item.blocks.enumerated().reversed() {
                guard case .code(let code) = block, code.kind == .text else { continue }
                if !words.isEmpty {
                    let parts: [String] = [code.text, files[code.text] ?? "", code.language ?? ""]
                    let haystack = parts.joined(separator: " ").lowercased()
                    guard words.allSatisfy({ haystack.contains($0) }) else { continue }
                }
                out.append(AllCodeEntry(id: "\(item.id)#\(i)", itemID: item.id, code: code, at: item.entry.at))
            }
        }
        return out
    }

    /// Its first line that isn't blank.
    var firstLine: String {
        code.text.split(separator: "\n").first { !$0.allSatisfy(\.isWhitespace) }.map(String.init) ?? ""
    }

    /// "0042_bench_runs.sql · 9:14" for a block that is a written file (`files`, by its text), else "Reply · 9:14".
    func place(files: [String: String]) -> String {
        let place = files[code.text].map { ($0 as NSString).lastPathComponent } ?? "Reply"
        guard let at else { return place }
        return "\(place) · \(PromptBubble.time(at))"
    }
}

/// What a key in All code asks the panel to do; the window's key monitor sends it (`WorkspaceUI.allCodeCommand`).
enum AllCodeCommand: Equatable {
    case copy, open, runInShell, showInChat
}

/// All code (screen 11, MD4): every code block in the open tab's session, newest first, over the chat. Type to
/// filter; ↑ ↓ pick; ↵ copies, ⌘O opens the file it is, ⌘↵ runs it in a new Terminal (typed in, not run), ⌥↵ shows
/// it in the chat; esc closes. Its keys come through the window's key monitor, like the search box's. The count, the
/// rows, the picked block and the keys are drawn from `AllCodeSource`'s tree; the field and the frame are the panel's.
struct AllCodePanel: View {
    let ui: WorkspaceUI
    let session: ChatSession
    let maxHeight: CGFloat

    @FocusState private var fieldFocused: Bool
    @Namespace private var selection
    @Environment(\.codeActions) private var actions

    static let width: CGFloat = 660

    var body: some View {
        @Bindable var ui = ui
        let entries = AllCodeEntry.list(session.items, files: session.codeFiles, query: ui.allCodeQuery)
        let picked = entries.first { $0.id == ui.allCodeSelection } ?? entries.first
        let tree = AllCodeSource.tree(entries, picked: picked, query: ui.allCodeQuery, files: session.codeFiles)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("All code")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                TextField("Type to filter", text: $ui.allCodeQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.textPrimary)
                    .focused($fieldFocused)
                if let count = tree.node("@count") {
                    BlockView(count.value)
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 46)
            Rectangle().fill(Theme.hairline(0.06)).frame(height: 1)
            if let empty = tree.node("@empty") {
                BlockView(empty.value)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 22)
                    .transition(.opacity)
            } else {
                list(tree.pickable, entries: entries, picked: picked)
                if let picked, let preview = tree.node("@preview:\(picked.id)") {
                    BlockView(preview.value)
                        .environment(\.chatColumnWidth, Self.width - 24)
                        .frame(maxHeight: 260, alignment: .top)
                        .clipped()
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                        .id(picked.id)
                        .transition(.opacity)
                }
            }
            Rectangle().fill(Theme.hairline(0.06)).frame(height: 1)
            if let hints = tree.node("@hints") {
                BlockView(hints.value)
                    .padding(.horizontal, 16)
                    .frame(height: 36)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(width: Self.width, alignment: .leading)
        .frame(maxHeight: maxHeight, alignment: .top)
        .background {
            RoundedRectangle(cornerRadius: 14).fill(Theme.card)
                .shadow(color: Theme.popoverShadow, radius: 24, y: 10)
        }
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.popoverHairline, lineWidth: 1))
        .clipShape(.rect(cornerRadius: 14))
        .animation(Motion.hover, value: entries.map(\.id))
        .onAppear { fieldFocused = true }
        .onChange(of: ui.allCodeFocusRequest) { fieldFocused = true }
        .onChange(of: ui.allCodeQuery) { ui.allCodeSelection = nil }
        .onChange(of: entries.map(\.id), initial: true) { _, ids in ui.allCodeIDs = ids }
        .onChange(of: ui.allCodeCommand?.serial) {
            guard let command = ui.allCodeCommand?.command, let picked else { return }
            run(command, on: picked)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("All code")
    }

    private func list(_ rows: [BlockNode], entries: [AllCodeEntry], picked: AllCodeEntry?) -> some View {
        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(spacing: 2) {
                    ForEach(rows) { node in
                        row(node, on: node.id == picked?.id)
                            .id(node.id)
                            .onTapGesture(count: 2) {
                                if let entry = byID[node.id] { run(.copy, on: entry) }
                            }
                            .onTapGesture { ui.allCodeSelection = node.id }
                    }
                }
                .padding(6)
            }
            .frame(maxHeight: 4 * 34 + 12)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: picked?.id) { _, id in
                guard let id else { return }
                withAnimation(Motion.hover) { proxy.scrollTo(id) }
            }
        }
    }

    private func row(_ node: BlockNode, on: Bool) -> some View {
        BlockView(node.value)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background {
                if on {
                    RoundedRectangle(cornerRadius: 8).fill(Theme.overlay(0.07))
                        .matchedGeometryEffect(id: "pick", in: selection)
                }
            }
            .contentShape(.rect)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func run(_ command: AllCodeCommand, on entry: AllCodeEntry) {
        let file = session.codeFiles[entry.code.text]
        switch command {
        case .copy:
            Clipboard.copy(CodeFiles.copyText(entry.code.text, file: file))
            ui.closeAllCode()
            actions?.copied(entry.code.lineCount)
        case .open:
            guard let file else { return }
            ui.closeAllCode()
            actions?.showFile(file)
        case .runInShell:
            guard entry.code.runsInShell else { return }
            ui.closeAllCode(refocus: false)
            actions?.runInShell(entry.code.shellCommand)
        case .showInChat:
            ui.closeAllCode(refocus: false)
            session.reveal(entry.itemID)
        }
    }
}
