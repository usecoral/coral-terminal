import CoralHistory
import CoralKit
import CoralParts
import SwiftUI

/// One conversation entry in the Chat face (screens 18 and 20).
struct ChatEntryView: View {
    let item: ChatItem
    /// The newest steps while the tab works: their dot turns blue.
    var live = false

    var body: some View {
        switch item.entry.kind {
        case .prompt where item.unverifiedMod:
            // Framed like a mod's send, but no send of Coral's: never shown as the person's own words.
            UnverifiedModBubble(entry: item.entry)
        case .prompt where item.fromMod != nil:
            // A mod's message (I3.3): Coral's own bubble, which the mod can't style or copy.
            // An agent's message reads as a message (AM5); a mod's as the framed data it is.
            if let mark = item.fromMod, mark.sender.provenance == .agent, mark.sender != .missionEdit,
               let words = AgentSendText.body(item.entry.text, nonce: mark.nonce) {
                AgentMessageBubble(mark: mark, text: words)
            } else if let mark = item.fromMod { ModSendBubble(mark: mark, inTranscript: !item.isPendingMod) }
        case .prompt:
            // Hand off (T5.14): Coral's note request reads as one line; a new tab's first message shows its two files.
            if HandoffPrompt.isRequest(item.entry.text) {
                HandoffRequestLine()
            } else if let files = TerminalHandoffs.files(inPrompt: item.entry.text) {
                HandoffStartBubble(entry: item.entry, files: files)
            } else {
                PromptBubble(entry: item.entry)
            }
        case .steps: StepsLine(entry: item.entry, live: live)
        case .reply:
            VStack(alignment: .leading, spacing: 10) {
                ReplyBlocks(blocks: item.blocks)
                    .environment(\.chatEntry, item.id)
                ReplyFiles(text: item.entry.text)
                // Rules the agent was blocked from (AL5), with the card that allows them.
                AllowRulesBlock(item: item)
                // Lines it asked to put in a file (FE1): Add opens the file on the right with them.
                FileAddsBlock(item: item)
            }
        case .turnEnd: TurnEndLine(entry: item.entry)
        case .failure: FailureLine(text: item.entry.text)
        case .unknown: EmptyView()
        }
    }
}

/// The user's message: "You · 9:12" over a soft bubble on the right that hugs the text. On hover a bookmark
/// beside the header saves it as a prompt (T5.12 SP3). Images pasted into it (T5.7) show under the bubble as
/// thumbnails, and their "[Image #N]" leaves the text; a message of images only has no bubble.
struct PromptBubble: View {
    let entry: ConversationEntry
    @State private var hovering = false
    @Environment(\.chatImages) private var chatImages

    var body: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 16, bottomLeadingRadius: 16, bottomTrailingRadius: 6,
                                           topTrailingRadius: 16)
        // An edited email or message rides in front for the agent: here it is a chip over the person's own words.
        let (edits, whole) = SentEdit.split(chatImages?.text(of: entry) ?? entry.text)
        // Coral's note about a mentioned agent (T5.24) is a click away, not in the person's words.
        let text = AgentMention.withoutNote(whole)
        VStack(alignment: .trailing, spacing: 6) {
            HStack(spacing: 6) {
                if entry.origin != .coral, !text.isEmpty {
                    SaveBookmark { SavedPromptsModel.shared.requestSave(text) }
                        .opacity(hovering ? 1 : 0)
                        .allowsHitTesting(hovering)
                        .animation(Motion.hover, value: hovering)
                }
                Text(Self.header(entry))
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textTertiary)
            }
            if !edits.isEmpty { SentEditChips(edits: edits) }
            // A request to change the app's own window shows as its name and words, with the full text a click away.
            if let asked = AskedLine.parts(text) {
                AskedBubble(pieces: asked, full: entry.text, shape: shape)
            } else if !text.isEmpty {
                Text(text == whole ? AttributedString(TextDirection.shown(text, in: TextDirection.layout(text))) : AgentMention.shown(text))
                    .font(TypeScale.prompt)
                    .lineSpacing(3)
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    // A Hebrew message's lines align right inside the bubble; the bubble stays where it is.
                    .readingDirection(of: text)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Theme.overlay(0.08), in: shape)
                    .overlay(shape.strokeBorder(Theme.hairline(0.06), lineWidth: 1))
            }
            if text != whole { GuideText(full: whole) }
            if let chatImages, !entry.images.isEmpty {
                PromptImages(entry: entry, context: chatImages)
            }
        }
        .padding(.leading, 64)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .onHover { hovering = $0 }
        // VoiceOver and keyboard users reach the same thing without hovering.
        .accessibilityAction(named: "Save as a prompt") { SavedPromptsModel.shared.requestSave(text) }
    }

    /// "You · 9:12", "You on iPhone · 9:12", "Coral note · 9:12"; an older day adds its date.
    static func header(_ entry: ConversationEntry, now: Date = Date()) -> String {
        let who = switch entry.origin {
        case .phone: "You on iPhone"
        case .coral: "Coral note"
        default: "You"
        }
        guard let at = entry.at else { return who }
        return "\(who) · \(time(at, now: now))"
    }

    static func time(_ at: Date, now: Date = Date()) -> String {
        let clock = at.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDate(at, inSameDayAs: now) { return clock }
        return "\(at.formatted(.dateTime.month(.abbreviated).day())), \(clock)"
    }
}

/// What the bubble shows for a message that asks to change the app's own window: nil = show the text as always.
@MainActor
enum AskedLine {
    struct Pieces: Equatable {
        var chip: String
        var words: String
    }

    /// Only a message that names this build's own guide is shown short, under "with Coral's guide": a line pasted
    /// from somewhere, shaped like Coral's but naming another file, shows whole like any other text.
    /// Nothing at all in a build without Parts.
    static func parts(_ text: String, guide: String = PartAsks.guidePath(PartsManager.shared.folder),
                      available: Bool = PartsManager.shared.isAvailable) -> Pieces? {
        guard available, let shown = PartRequest.shown(text), shown.guide == guide else { return nil }
        return Pieces(chip: shown.name ?? "Make it yours", words: shown.words)
    }
}

/// The bubble for such a message: a violet pill with the name, then the words; under it "with Coral's guide",
/// which shows the exact text that was sent.
private struct AskedBubble: View {
    let pieces: AskedLine.Pieces
    let full: String
    let shape: UnevenRoundedRectangle

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(pieces.chip)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.yoursText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Theme.yoursPill, in: Capsule())
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                Text(TextDirection.shown(pieces.words, in: TextDirection.layout(pieces.words)))
                    .font(TypeScale.prompt)
                    .lineSpacing(3)
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .readingDirection(of: pieces.words)
                    .frame(minWidth: 80, alignment: .leading)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(Theme.overlay(0.08), in: shape)
            .overlay(shape.strokeBorder(Theme.hairline(0.06), lineWidth: 1))
            .contextMenu {
                // Copy gives the whole message that was sent, not the shortened line.
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(full, forType: .string)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("About \(pieces.chip): \(pieces.words)")

            GuideText(full: full)
        }
    }
}

/// "with Coral's guide" under a message Coral added words to: a click shows exactly what was sent.
private struct GuideText: View {
    let full: String
    @State private var open = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Button {
                withAnimation(Motion.standard) { open.toggle() }
            } label: {
                Text("with Coral's guide")
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textTertiary)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("With Coral's guide. Shows the full message.")
            .accessibilityValue(open ? "shown" : "hidden")

            if open {
                Text(full)
                    .font(TypeScale.mono(11))
                    .foregroundStyle(Theme.textTertiary)
                    .textSelection(.enabled)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -4)))
            }
        }
    }
}

/// A message a mod sent with the person's yes (I3.3, `agents.send`): "From GitHub · you said yes · 9:52" over a dashed
/// bubble on the right with the first lines of what went in, and "Show what was sent", which opens the exact text.
/// Coral draws all of it from the mark, with its own counts: the name is cleaned (`AgentSendText.name`) and the text
/// shows as plain monospace, never styled. A paste for the person to send says so until the transcript has it.
struct ModSendBubble: View {
    let mark: ModSendMark
    /// The agent's file has this message (not just Coral's record of it).
    var inTranscript = true
    @State private var open = false

    var body: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 16, bottomLeadingRadius: 16, bottomTrailingRadius: 6,
                                           topTrailingRadius: 16)
        VStack(alignment: .trailing, spacing: 4) {
            let header = Self.header(mark, inTranscript: inTranscript)
            HStack(spacing: 5) {
                ModSendGlyph(sender: mark.sender, size: 11)
                Text(header)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(header.replacingOccurrences(of: " · ", with: ", "))
            VStack(alignment: .leading, spacing: 8) {
                Text(mark.preview)
                    .font(TypeScale.mono(12))
                    .lineSpacing(4)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    // Plain text only: never read as a link or a direction mark.
                    .environment(\.layoutDirection, .leftToRight)
                Button {
                    open.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Text("Show what was sent · \(ModSendWords.lines(mark.lines))")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.textStrong)
                        Icon(.arrowDown, .small)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .padding(.leading, 6)
                    .padding(.trailing, 4)
                    .padding(.vertical, 2)
                    .background(Theme.overlay(0.08), in: .rect(cornerRadius: 6))
                    .contentShape(.rect(cornerRadius: 6))
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("Show what was sent, \(ModSendWords.lines(mark.lines))")
                .popover(isPresented: $open, arrowEdge: .bottom) {
                    ModSendText(title: mark.pasted ? "Pasted for \(PreviewPolicy.agentWord(mark.agentName))" : "Sent to \(PreviewPolicy.agentWord(mark.agentName))",
                                detail: "By \(PreviewPolicy.agentWord(mark.sender.name)) at \(PromptBubble.time(mark.at)) · "
                                    + ModSendWords.counts(lines: mark.lines, bytes: mark.bytes, hidden: mark.hidden),
                                text: mark.text)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 8)
            .background(Theme.overlay(0.03), in: shape)
            .overlay(shape.strokeBorder(Theme.hairline(0.22), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        }
        .padding(.leading, 64)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .contain)
    }

    /// "From GitHub · you said yes · 9:52" for a mod Coral ships. Any other starts "Community mod", then its name and
    /// maker: "Community mod · Sentry issues · by mira-k · you said yes · 9:58". A paste says "pasted for you to send"
    /// until the transcript has it, then "you sent it".
    static func header(_ mark: ModSendMark, inTranscript: Bool = true, now: Date = Date()) -> String {
        // Another agent's message (AS1, "from Claude 4"): no yes of the person's was asked for this one.
        if mark.sender.provenance == .agent { return "From \(PreviewPolicy.agentWord(mark.sender.name)) · \(PromptBubble.time(mark.at, now: now))" }
        let who = switch mark.sender.provenance {
        case .bundled, .agent: "From \(PreviewPolicy.agentWord(mark.sender.name))"
        case .community:
            "Community mod"
                + (mark.sender.name == ModSender.communityName ? "" : " · \(mark.sender.name)")
                + (mark.sender.author.map { " · by \($0)" } ?? "")
        }
        let how = !mark.pasted ? "you said yes" : inTranscript ? "you sent it" : "pasted for you to send"
        return "\(who) · \(how) · \(PromptBubble.time(mark.at, now: now))"
    }
}

/// A prompt in the agent's file framed like a mod's send that no send of this window's claims (another window's, a
/// restart's, or text made to look like one): "Unverified mod message", its first lines, and the exact text a click
/// away. Never drawn as the person's own.
struct UnverifiedModBubble: View {
    let entry: ConversationEntry
    @State private var open = false

    var body: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 16, bottomLeadingRadius: 16, bottomTrailingRadius: 6,
                                           topTrailingRadius: 16)
        let lines = entry.text.split(separator: "\n", omittingEmptySubsequences: false).count
        VStack(alignment: .trailing, spacing: 4) {
            Text(Self.header(entry))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.needsText)
                .lineLimit(1)
            VStack(alignment: .leading, spacing: 8) {
                Text(AgentSendText.visible(entry.text.split(separator: "\n").prefix(2).joined(separator: "\n")))
                    .font(TypeScale.mono(12))
                    .lineSpacing(4)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(2)
                    .environment(\.layoutDirection, .leftToRight)
                Button { open.toggle() } label: {
                    Text("Show the message · \(ModSendWords.lines(lines))")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.textStrong)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.overlay(0.08), in: .rect(cornerRadius: 6))
                }
                .buttonStyle(PressStyle())
                .popover(isPresented: $open, arrowEdge: .bottom) {
                    ModSendText(title: "Unverified mod message",
                                detail: "Coral has no record of sending this · "
                                    + ModSendWords.counts(lines: lines, bytes: entry.text.utf8.count),
                                text: entry.text)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 8)
            .overlay(shape.strokeBorder(Theme.needsText.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        }
        .padding(.leading, 64)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .contain)
    }

    static func header(_ entry: ConversationEntry, now: Date = Date()) -> String {
        "Unverified mod message" + (entry.at.map { " · " + PromptBubble.time($0, now: now) } ?? "")
    }
}

/// Counts as the strip and the bubble say them.
enum ModSendWords {
    static func lines(_ n: Int) -> String { n == 1 ? "1 line" : "\(n) lines" }

    /// "6 KB", as the rest of the app says sizes.
    static func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    /// "84 lines · 6 KB", and "· 3 hidden characters removed" when Coral took any out: Coral's own counts.
    static func counts(lines: Int, bytes: Int, hidden: Int = 0) -> String {
        let removed = hidden == 0 ? "" : hidden == 1 ? " · 1 hidden character removed" : " · \(hidden) hidden characters removed"
        return "\(Self.lines(lines)) · \(size(bytes))\(removed)"
    }
}

/// The exact text a mod sends or sent (I3.3's popover, and the waiting strip's Show): a title, Coral's counts, Copy,
/// and the text itself in monospace, scrolling past 240 pt. Copy gives the text as it goes in.
struct ModSendText: View {
    let title: String
    let detail: String
    let text: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Theme.textStrong)
                    Text(detail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textTertiary)
                }
                Spacer(minLength: 8)
                CTButton(copied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    withAnimation(Motion.hover) { copied = true }
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.5))
                        withAnimation(Motion.hover) { copied = false }
                    }
                }
                .accessibilityLabel(copied ? "Copied" : "Copy the text")
            }
            ScrollView {
                // Anything that would draw nothing shows as <U+XXXX>: what is seen is what goes in.
                Text(AgentSendText.visible(text))
                    .font(TypeScale.mono(11.5))
                    .lineSpacing(4)
                    .foregroundStyle(Theme.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .environment(\.layoutDirection, .leftToRight)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            }
            .frame(maxHeight: 240)
            .fixedSize(horizontal: false, vertical: true)
            .background(Theme.sheetField, in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline(0.06), lineWidth: 1))
            .accessibilityLabel("The exact text")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 520)
    }
}

/// The sending mod's mark: GitHub's own for Coral's GitHub mod, else the name's first letter on a tile, never an image
/// the mod supplies.
struct ModSendGlyph: View {
    let sender: ModSender
    let size: CGFloat

    /// GitHub's mark (viewBox 14), as the Figma frame I3.3 has it.
    static let github = Path(SVGPath.parse(githubData))
    static let githubData = "M7 0C3.1325 0 0 3.1325 0 7C0 10.0975 2.00375 12.7137 4.78625 13.6413C5.13625 13.7025 5.2675 13.4925 5.2675 13.3088C5.2675 13.1425 5.25875 12.5913 5.25875 12.005C3.5 12.3288 3.045 11.5763 2.905 11.1825C2.82625 10.9812 2.485 10.36 2.1875 10.1937C1.9425 10.0625 1.5925 9.73875 2.17875 9.73C2.73 9.72125 3.12375 10.2375 3.255 10.4475C3.885 11.5062 4.89125 11.2088 5.29375 11.025C5.355 10.57 5.53875 10.2638 5.74 10.0887C4.1825 9.91375 2.555 9.31 2.555 6.6325C2.555 5.87125 2.82625 5.24125 3.2725 4.75125C3.2025 4.57625 2.9575 3.85875 3.3425 2.89625C3.3425 2.89625 3.92875 2.7125 5.2675 3.61375C5.8275 3.45625 6.4225 3.3775 7.0175 3.3775C7.6125 3.3775 8.2075 3.45625 8.7675 3.61375C10.1063 2.70375 10.6925 2.89625 10.6925 2.89625C11.0775 3.85875 10.8325 4.57625 10.7625 4.75125C11.2087 5.24125 11.48 5.8625 11.48 6.6325C11.48 9.31875 9.84375 9.91375 8.28625 10.0887C8.54 10.3075 8.75875 10.7275 8.75875 11.3837C8.75875 12.32 8.75 13.0725 8.75 13.3088C8.75 13.4925 8.88125 13.7113 9.23125 13.6413C10.6209 13.1721 11.8284 12.279 12.6839 11.0877C13.5393 9.89631 13.9996 8.46668 14 7C14 3.1325 10.8675 0 7 0Z"

    var body: some View {
        Group {
            if sender.showsGitHubMark {
                ViewBoxFill(path: Self.github, box: 14, eoFill: false, color: Theme.textStrong)
            } else {
                Text(String(sender.name.prefix(1)).uppercased())
                    .font(.system(size: size * 0.7, weight: .bold))
                    .foregroundStyle(Theme.textStrong)
                    .frame(width: size, height: size)
                    .background(Theme.overlay(0.14), in: .rect(cornerRadius: size * 0.25))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// The bookmark that saves a sent message as a prompt.
private struct SaveBookmark: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Icon(.bookmark, .regular)
                .foregroundStyle(hovering ? Theme.coralText : Theme.textTertiary)
                .frame(width: 18, height: 16)
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .tip("Save as a prompt")
        .accessibilityLabel("Save as a prompt")
    }
}

/// A message the agent hasn't read yet: "Queued" over the user's bubble, faded until it moves into the conversation.
struct QueuedBubble: View {
    let text: String

    var body: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 16, bottomLeadingRadius: 16, bottomTrailingRadius: 6,
                                           topTrailingRadius: 16)
        let (edits, whole) = SentEdit.split(text)
        let words = AgentMention.withoutNote(whole)
        VStack(alignment: .trailing, spacing: 6) {
            Text("Queued")
                .font(TypeScale.small)
                .foregroundStyle(Theme.textTertiary)
                .accessibilityHidden(true)
            if !edits.isEmpty { SentEditChips(edits: edits) }
            Text(words == whole ? AttributedString(TextDirection.shown(words, in: TextDirection.layout(words))) : AgentMention.shown(words))
                .font(TypeScale.prompt)
                .lineSpacing(3)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .readingDirection(of: words)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .overlay(shape.strokeBorder(Theme.hairline(0.14), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                .accessibilityLabel("Queued: \(words)")
        }
        .padding(.leading, 64)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

/// The tools run between two messages, folded to one chip: a dot, what they did, "4 steps" and a chevron. A
/// click opens one row per step in place.
struct StepsLine: View {
    let entry: ConversationEntry
    let live: Bool
    @State private var open: Bool
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.codeActions) private var actions

    init(entry: ConversationEntry, live: Bool, open: Bool = false) {
        self.entry = entry
        self.live = live
        _open = State(initialValue: open)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Folded, the newest file written here keeps its link beside the chip, laid out next to it (never over it:
            // the chip's summary can be any length); open, its row has it.
            HStack(spacing: 8) {
                Button {
                    withAnimation(Motion.standard) { open.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(live ? Theme.working : Theme.done)
                            .frame(width: 6, height: 6)
                        Text(summary)
                            .font(.system(size: 12.5))
                            .foregroundStyle(hovering ? Theme.textPrimary : Theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text(count)
                            .font(TypeScale.caption)
                            .foregroundStyle(Theme.textTertiary)
                            .fixedSize()
                        Icon(.arrowRight, .body, .medium)
                            .foregroundStyle(Theme.textTertiary)
                            .rotationEffect(.degrees(open ? 90 : 0))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Theme.overlay(hovering ? 0.05 : 0.03), in: .rect(cornerRadius: 8))
                    .contentShape(.rect(cornerRadius: 8))
                }
                .buttonStyle(PressStyle())
                .onHover { over in withAnimation(Motion.hover) { hovering = over } }
                .animation(Motion.status, value: live)
                .accessibilityLabel("\(summary), \(count)")
                .accessibilityHint(open ? "Hide the steps" : "Show the steps")
                if !open, let actions, let path = entry.steps.compactMap(StepRow.openablePath).last {
                    OpenOnRight(shown: actions.isFileShown(path)) { actions.showFile(path) }
                        .transition(.opacity)
                }
            }

            if open {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(entry.steps.enumerated()), id: \.offset) { _, step in
                        StepRow(step: step)
                    }
                }
                .padding(.leading, 14)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -6)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var summary: String {
        let text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "Worked" : text
    }

    private var count: String { entry.steps.count == 1 ? "1 step" : "\(entry.steps.count) steps" }
}

/// One tool call: its kind's symbol, what it touched (one line, cut in the middle), and an edit's +a −r. A Markdown
/// file the agent wrote gets "Open on the right" (screen 11); nothing opens by itself.
struct StepRow: View {
    let step: ConversationEntry.Step
    @Environment(\.codeActions) private var actions

    var body: some View {
        HStack(spacing: 8) {
            Icon(Self.symbol(step.kind), size: 14)
                .foregroundStyle(Theme.textTertiary)
                .frame(width: 14)
            Text(step.text)
                .font(TypeScale.mono(12))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if step.kind == .edit, step.added != nil || step.removed != nil {
                HStack(spacing: 4) {
                    if let added = step.added { Text("+\(added)").foregroundStyle(Theme.diffAdded) }
                    if let removed = step.removed { Text("\u{2212}\(removed)").foregroundStyle(Theme.diffRemoved) }
                }
                .font(TypeScale.mono(12))
                .fixedSize()
            }
            if let actions, let path = Self.openablePath(step) {
                OpenOnRight(shown: actions.isFileShown(path)) { actions.showFile(path) }
            }
        }
    }

    /// An edit's file, when the transcript names its path: it can show on the right.
    static func openablePath(_ step: ConversationEntry.Step) -> String? {
        guard step.kind == .edit, let path = step.path, !path.isEmpty else { return nil }
        return path
    }

    static func symbol(_ kind: ConversationEntry.Step.Kind) -> HugeIcon {
        switch kind {
        case .read: .file
        case .edit: .pencil
        case .command: .terminal
        case .search: .search
        case .web: .globe
        case .agent: .users
        case .other: .circle
        }
    }
}

/// The files a reply names that exist (`CodeFiles.mentions`), one chip each under it (screen 11): each opens on the
/// right. Buttons, never links inside the reply's selectable text.
struct ReplyFiles: View {
    let text: String
    @Environment(\.codeActions) private var actions

    var body: some View {
        if let actions {
            let files = Self.names(in: text).compactMap { name in actions.mention(name).map { (name, $0) } }
            if !files.isEmpty {
                ChipFlow(spacing: 6) {
                    ForEach(files.prefix(8), id: \.1) { name, path in
                        FileChip(name: name, path: path, actions: actions)
                    }
                }
                .transition(.opacity)
            }
        }
    }

    /// Names in the text that may be files, in order, each once (`CodeFiles.fileNames`).
    static func names(in text: String) -> [String] { CodeFiles.fileNames(in: text) }
}

/// "docs/TEST.md  Open on the right": a file the reply named; "On the right" while it shows there.
private struct FileChip: View {
    let name: String
    let path: String
    let actions: CodeActions
    @State private var hovering = false

    var body: some View {
        let shown = actions.isFileShown(path)
        Button {
            actions.showFile(path)
        } label: {
            HStack(spacing: 6) {
                Icon(.file, .caption)
                    .foregroundStyle(Theme.textTertiary)
                Text(StepRowPath.short(name))
                    .font(TypeScale.mono(12))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(shown ? "On the right" : "Open on the right")
                    .font(TypeScale.chip)
                    .foregroundStyle(Theme.coralText)
                    .contentTransition(.opacity)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Theme.overlay(shown ? 0.09 : hovering ? 0.07 : 0.04), in: .rect(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.hairline(0.06), lineWidth: 1))
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .animation(Motion.standard, value: shown)
        .tip(shown ? "Showing on the right" : "Show this file on the right")
        .accessibilityLabel("\(name), open on the right")
    }
}

/// Paths as the steps show them: the last two parts.
enum StepRowPath {
    static func short(_ path: String) -> String {
        let parts = path.split(separator: "/")
        return parts.count > 2 ? parts.suffix(2).joined(separator: "/") : path
    }
}

/// "Open on the right" on a Markdown file's step, a coral wash; "On the right" while it shows there.
private struct OpenOnRight: View {
    let shown: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(shown ? "On the right" : "Open on the right")
                .font(TypeScale.chip)
                .foregroundStyle(Theme.coralText)
                .contentTransition(.opacity)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Theme.coral.opacity(shown ? 0.18 : hovering ? 0.16 : 0.10), in: .rect(cornerRadius: 5))
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
        .animation(Motion.standard, value: shown)
        .fixedSize()
        .tip(shown ? "Showing on the right" : "Show this file on the right")
    }
}

/// "Done in 2m 14s · 3 files changed". Parts the transcript doesn't know are left out; cost never shows.
struct TurnEndLine: View {
    let entry: ConversationEntry

    var body: some View {
        Text(Self.text(entry))
            .font(TypeScale.small)
            .foregroundStyle(Theme.textTertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func text(_ entry: ConversationEntry) -> String {
        var parts: [String] = []
        if let duration = entry.duration { parts.append("Done in \(Self.duration(duration))") } else { parts.append("Done") }
        if let files = entry.filesChanged, files > 0 { parts.append(files == 1 ? "1 file changed" : "\(files) files changed") }
        return parts.joined(separator: " · ")
    }

    /// "14s", "2m 14s", "1h 3m".
    static func duration(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded()))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return s % 60 == 0 ? "\(s / 60)m" : "\(s / 60)m \(s % 60)s" }
        let m = (s % 3600) / 60
        return m == 0 ? "\(s / 3600)h" : "\(s / 3600)h \(m)m"
    }
}

/// A turn that stopped on an error, in one red line.
struct FailureLine: View {
    let text: String

    var body: some View {
        Text(text)
            .font(TypeScale.body)
            .foregroundStyle(Theme.failure)
            .lineLimit(1)
            .truncationMode(.tail)
            .tip(text)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// While the agent works: a breathing blue dot, "Writing", and what it's doing now (screen 20). From a send until the
/// agent names anything: "Thinking".
struct NowLine: View {
    /// nil: nothing to name yet, so it says "Thinking".
    let now: String?
    /// While the agent starts (T5.16): "Starting Codex…" in place of "Thinking".
    var starting: String? = nil
    @State private var breathes = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(Theme.working)
                .opacity(breathes ? 0 : 1)
                // Turned by Core Animation: a SwiftUI animation here drew the whole chat again on every frame.
                .overlay {
                    if breathes { LiveMotion(shape: .breathe(diameter: 6, low: 0.35, half: 0.9), color: Theme.working) }
                }
                .frame(width: 6, height: 6)
            Text(starting ?? (now == nil ? "Thinking" : "Writing"))
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.textSecondary)
                .contentTransition(.opacity)
            if starting == nil, let now {
                Text(now)
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .contentTransition(.opacity)
                    .transition(.opacity)
            }
        }
        .animation(Motion.standard, value: now)
        .animation(Motion.standard, value: starting)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .onAppear { breathes = !reduceMotion }
    }
}
