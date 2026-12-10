import Foundation

// P0.4: the data sources of screens 3 and 11. Each reads what its panel shows and gives it back as a `BlockTree`;
// the panel draws the tree and adds only its own frame. A source never draws and never acts: picking or opening a
// node is the panel's, by the node's id.

/// Screen 3, Needs you (the bell's dropdown): every tab waiting on you, the open project's first.
@MainActor
enum NeedsSource {
    /// The header with its count, then one agent row per tab (picked by tab id) and the ↵ hint, or the empty line.
    /// `selection` is the highlighted row, for the hint's words.
    static func tree(_ model: any WorkspaceReading, selection: Int) -> BlockTree {
        let items = model.needsYouItems()
        var nodes = [BlockNode(id: "@header", value: .header(title: "Needs you", count: items.isEmpty ? nil : items.count))]
        guard !items.isEmpty else {
            nodes.append(BlockNode(id: "@empty", value: .note(text: "Nothing needs you", style: .body, numeric: false)))
            return BlockTree(nodes: nodes)
        }
        for item in items {
            nodes.append(BlockNode(id: item.id, value: .agentRow(
                kind: item.tab.kind, status: item.tab.status, name: item.tab.agentName, place: item.project.name,
                placeColor: item.project.color, line: item.line), pickable: true))
        }
        nodes.append(BlockNode(id: "@hint", value: .note(text: selection == 0 ? "↵ opens the first" : "↵ opens it",
                                                        style: .small, numeric: false)))
        return BlockTree(nodes: nodes)
    }
}

/// Screen 11, a file on the right (MD2, MD3): the spinner, "File not found", the Markdown rendered, or the code (or a
/// Markdown file's source) with line numbers; then the line count.
@MainActor
enum FileSource {
    static func tree(_ doc: FileDoc) -> BlockTree {
        var nodes: [BlockNode]
        switch doc.state {
        case .loading:
            nodes = [BlockNode(id: "@content", value: .loading)]
        case .missing:
            nodes = [BlockNode(id: "@content", value: .emptyState(title: "File not found", line: "It was moved or deleted.",
                                                                 compact: true))]
        case .loaded where doc.isImage && doc.image != nil:
            // The pane draws the picture itself (`FileImage`); the tree has only its size.
            nodes = [BlockNode(id: "@content", value: .loading)]
            if let size = doc.pixelSize {
                nodes.append(BlockNode(id: "@count", value: .note(text: "\(Int(size.width)) × \(Int(size.height))",
                                                                 style: .small, numeric: true)))
            }
        case .loaded where doc.binary:
            // Quick Look draws it in the pane (`FilePreview`); the tree has only its kind and size.
            nodes = [BlockNode(id: "@content", value: .loading),
                     BlockNode(id: "@count", value: .note(text: doc.kindLine, style: .small, numeric: true))]
        case .loaded:
            let rendered = doc.isMarkdown && doc.mode == .rendered
            // The tree carries the text; the reader's own lines and blocks stand ready for the blocks that draw it,
            // however many other files were shown since (`BlockDerived` keeps only a few).
            if rendered {
                BlockDerived.remember(markdown: doc.blocks, of: doc.text)
            } else {
                BlockDerived.remember(lines: doc.lines, of: doc.text, language: doc.language)
            }
            nodes = [BlockNode(id: "@content", value: rendered ? .markdown(text: doc.text)
                                                               : .codeFile(text: doc.text, language: doc.language))]
            let count = doc.truncated ? "First 2 MB shown" : doc.lineCount == 1 ? "1 line" : "\(doc.lineCount) lines"
            nodes.append(BlockNode(id: "@count", value: .note(text: count, style: .small, numeric: true)))
        }
        return BlockTree(nodes: nodes)
    }
}

/// Screen 11, All code (MD4): how many blocks match, one row per block (picked by its entry id) and the picked one in
/// full, or what the empty list says; then the keys.
@MainActor
enum AllCodeSource {
    static let hints: [KeyHintsBlock.Hint] = [
        .init(key: "↑↓", label: "pick"), .init(key: "↵", label: "copy"), .init(key: "⌘O", label: "open"),
        .init(key: "⌘↵", label: "run in shell"), .init(key: "⌥↵", label: "show in chat"), .init(key: "esc", label: "close"),
    ]

    /// `files` names the file each block is, by its text (`ChatSession.codeFiles`).
    static func tree(_ entries: [AllCodeEntry], picked: AllCodeEntry?, query: String,
                     files: [String: String]) -> BlockTree {
        var nodes = [BlockNode(id: "@count", value: .note(text: entries.count == 1 ? "1 block" : "\(entries.count) blocks",
                                                         style: .small, numeric: true))]
        if entries.isEmpty {
            nodes.append(BlockNode(id: "@empty", value: .note(
                text: query.isEmpty ? "No code in this session yet" : "No code matches “\(query)”",
                style: .body, numeric: false)))
        } else {
            for entry in entries {
                nodes.append(BlockNode(id: entry.id, value: .codeRow(
                    language: entry.code.language ?? "code", line: entry.firstLine,
                    place: entry.place(files: files), strong: entry.id == picked?.id), pickable: true))
            }
            if let picked {
                nodes.append(BlockNode(id: "@preview:\(picked.id)", value: .code(picked.code)))
            }
        }
        nodes.append(BlockNode(id: "@hints", value: .keyHints(hints)))
        return BlockTree(nodes: nodes)
    }
}
