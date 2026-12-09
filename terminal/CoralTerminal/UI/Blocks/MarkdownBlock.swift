import SwiftUI

/// `coral/markdown`: a Markdown file drawn as the chat draws a reply, a few blocks per row of a lazy stack so a long
/// file lays out only what shows; text can be selected. Scrolls by itself. The text column is the width it is shown at
/// less its margins, measured here. Taken from the file pane (screen 11, MD2).
struct MarkdownBlock: View {
    let blocks: [ReplyBlock]

    @State private var width: CGFloat = 520

    static let margin: CGFloat = 28
    static let blocksPerRow = 6

    var body: some View {
        let chunks = stride(from: 0, to: blocks.count, by: Self.blocksPerRow).map {
            Array(blocks[$0..<min($0 + Self.blocksPerRow, blocks.count)])
        }
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(chunks.indices, id: \.self) { i in
                    ReplyBlocks(blocks: chunks[i])
                }
            }
            .environment(\.chatColumnWidth, max(200, width - Self.margin * 2))
            .textSelection(.enabled)
            .padding(.horizontal, Self.margin)
            .padding(.vertical, 20)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}
