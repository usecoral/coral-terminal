import SwiftUI

/// `coral/code-file`: a whole file of code with line numbers, one row per line in a lazy stack, so only the lines on
/// screen are laid out and an 800-line migration opens at once. Lines stay whole; it scrolls both ways and starts at
/// its top left, as in an editor. Taken from the file pane (screen 11, MD3).
struct CodeFileBlock: View {
    /// The lines, already in syntax colors.
    let lines: [AttributedString]

    var body: some View {
        let digits = String(max(1, lines.count)).count
        ScrollView([.vertical, .horizontal]) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(lines.indices, id: \.self) { i in
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        Text(String(i + 1))
                            .foregroundStyle(Theme.textTertiary)
                            .frame(width: CGFloat(digits) * CodeContent.advance(TypeScale.codeSize), alignment: .trailing)
                            .accessibilityHidden(true)
                        Text(lines[i])
                            .foregroundStyle(Theme.textPrimary)
                            .fixedSize()
                    }
                    .padding(.vertical, TypeScale.codeLineSpacing / 2)
                }
            }
            .font(TypeScale.mono(TypeScale.codeSize))
            .textSelection(.enabled)
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .defaultScrollAnchor(.topLeading)
    }
}
