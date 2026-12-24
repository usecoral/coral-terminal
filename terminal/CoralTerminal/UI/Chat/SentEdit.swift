import SwiftUI

/// The person's version of an email or message, as it rides in front of a message they sent (`ReplyDraft.forAgent`).
/// The agent needs it with its fence; the person sees "Edited email" over their own words (Figma CC7).
struct SentEdit: Equatable, Sendable {
    var kind: ReplyDraft.Kind
    /// Everything between the fences, as it was sent.
    var text: String

    /// A sent message as its edits and the person's own words. Only what Coral itself writes is taken out, and all of
    /// it is in `edits`: anything else, down to one hidden character, stays in `words`.
    static func split(_ message: String) -> (edits: [SentEdit], words: String) {
        var edits: [SentEdit] = []
        var rest = message[...]
        while let (edit, after) = first(in: rest) {
            edits.append(edit)
            rest = after
        }
        return (edits, String(rest))
    }

    private static func first(in message: Substring) -> (SentEdit, Substring)? {
        for word in ["email", "message"] {
            guard let kind = ReplyDraft.Kind(rawValue: word) else { continue }
            let lead = "I edited the \(word) you wrote. My version:\n"
            guard message.hasPrefix(lead) else { continue }
            let fenced = message.dropFirst(lead.count)
            let ticks = fenced.prefix { $0 == "`" }
            let open = ticks + word + "\n"
            // An edit never goes on its own: after it come an empty line and the person's words.
            guard ticks.count >= 3, fenced.hasPrefix(open),
                  let close = fenced.range(of: "\n" + ticks + "\n\n") else { return nil }
            let start = fenced.index(fenced.startIndex, offsetBy: open.count)
            guard start <= close.lowerBound, close.upperBound < fenced.endIndex else { return nil }
            let text = String(fenced[start..<close.lowerBound])
            guard ReplyDraft.clean(text) == text else { return nil }
            return (SentEdit(kind: kind, text: text), fenced[close.upperBound...])
        }
        return nil
    }
}

/// "Edited email" over a sent message, one for each; a click opens the version that went, as plain text.
struct SentEditChips: View {
    let edits: [SentEdit]
    @State private var open: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(edits: [SentEdit], open: Int? = nil) {
        self.edits = edits
        _open = State(initialValue: open)
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            ChipFlow(spacing: 6, trailing: true) {
                ForEach(edits.indices, id: \.self) { i in
                    SentEditChip(kind: edits[i].kind, open: open == i) {
                        withAnimation(Motion.standard) { open = open == i ? nil : i }
                    }
                }
            }
            if let open, edits.indices.contains(open) {
                let text = edits[open].text
                Text(TextDirection.shown(text, in: TextDirection.layout(text)))
                    .font(TypeScale.prompt)
                    .lineSpacing(3)
                    .foregroundStyle(Theme.textSecondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .readingDirection(of: text)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Theme.overlay(0.04), in: .rect(cornerRadius: 10))
                    .id(open)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -4)))
            }
        }
    }
}

private struct SentEditChip: View {
    let kind: ReplyDraft.Kind
    let open: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text("Edited \(kind.rawValue)")
                    .font(.system(size: 12, weight: .medium))
                Icon(.arrowRight, .caption, .bold)
                    .accessibilityHidden(true)
                    .rotationEffect(.degrees(open ? 90 : 0))
            }
            .foregroundStyle(Theme.workingText)
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background {
                RoundedRectangle(cornerRadius: 7).fill(Theme.noteWash)
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.noteHairline, lineWidth: 1))
            }
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .tip(open ? "Hide your version" : "Show your version")
        .accessibilityLabel("Edited \(kind.rawValue)")
        .accessibilityValue(open ? "Your version is shown" : "Your version is hidden")
    }
}
