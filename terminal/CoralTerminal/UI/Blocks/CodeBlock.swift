import SwiftUI

/// `coral/code`: the Chat face's code block (`CodeBlockView`, screen 11) fed plain text. Wraps in a box with Copy, in
/// syntax colors for `language`, numbered from 2 lines; a drawing keeps its columns, a diff colors its lines. Outside a
/// tab it can only Copy (no `CodeActions` in the environment). `width` is the column it lays out for; without one it
/// keeps the column it is in. Used as is by a code block inside a reply's list item.
struct CodeBlock: View {
    let code: CodeContent
    var width: CGFloat? = nil

    @Environment(\.chatColumnWidth) private var column

    init(text: String, language: String? = nil, width: CGFloat? = nil) {
        self.init(code: CodeContent(text, info: language), width: width)
    }

    /// A block already parsed, as a reply holds it.
    init(code: CodeContent, width: CGFloat? = nil) {
        self.code = code
        self.width = width
    }

    var body: some View {
        CodeBlockView(code: code).environment(\.chatColumnWidth, width ?? column)
    }
}
