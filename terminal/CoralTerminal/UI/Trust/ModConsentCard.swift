import CoralParts
import SwiftUI

/// The consent card (P2.5, Figma B2 and S3, docs/36 §12.2): Coral's own card in the trust layer, over the whole
/// window on its dim, before a mod's powers are used in a project. Drawn only from what Coral read and pinned
/// (`ModConsentText`): every command with its program's full path and whole template, the amber "Runs with your
/// login" line where `CommandRisk` says so, and every other power. Esc is Don't allow; ↵ presses the ringed button,
/// which starts on Allow; Allow takes no press in the card's first moment (`ModConsent.armDelay`).
struct ModConsentCard: View {
    let ask: ModConsentAsk
    let consent: ModConsent
    @Namespace private var pill
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let rows = ModConsentText.rows(ask.manifest, programs: ask.programs, fresh: ask.fresh)
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(ModConsentText.title(ask))
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(ModConsentText.line(ask))
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textSecondary)
            }
            // Plain while the lists fit; a long list (up to 16 commands) scrolls inside the card. Capped, not framed:
            // a `.frame(maxHeight:)` takes the whole 380 and centers short lists, leaving a gap above and below.
            CappedHeight(height: 380) {
                ViewThatFits(in: .vertical) {
                    lists(rows)
                    ScrollView { lists(rows) }
                        .scrollBounceBehavior(.basedOnSize)
                }
            }
            HStack(spacing: 8) {
                Text(ModConsentText.note)
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textTertiary)
                Spacer(minLength: 8)
                SheetChoiceButton(title: "Don't allow", key: "esc", style: .plain, focused: ask.focus == .dontAllow) {
                    consent.answer(allow: false, by: .click)
                }
                SheetChoiceButton(title: "Allow", key: "↵", style: .coral, focused: ask.focus == .allow) {
                    consent.answer(allow: true, by: .click)
                }
                .disabled(ask.words?.noneChosen == true)
            }
        }
        .padding(22)
        .frame(width: 560, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 14).fill(Theme.card)
                .shadow(color: Theme.popoverShadow, radius: 18, y: 6)
        }
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.popoverHairline, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel(ModConsentText.title(ask))
        // Allow arms only once the card is on screen in the key window (`ModConsent.appeared`), and afresh each time.
        .onAppear { consent.appeared(ask.id) }
        .onDisappear { consent.disappeared(ask.id) }
    }

    private func lists(_ rows: [ModConsentRow]) -> some View {
        let words = WordsRowExtra(manifest: ask.manifest)
        return VStack(alignment: .leading, spacing: 12) {
            if ask.fresh.isEmpty {
                ModConsentList(title: "IT CAN", rows: rows, tone: .can, words: words)
                ModConsentList(title: "IT CAN'T", lines: ModConsentText.cannot(ask.manifest.powers))
            } else {
                // The new ones first, in amber (S3); then what it already had.
                ModConsentList(title: "NEW", rows: rows.filter(\.fresh), tone: .new, words: words)
                let still = rows.filter { !$0.fresh }
                if !still.isEmpty { ModConsentList(title: "STILL", rows: still, tone: .still, words: words) }
            }
            if let scope = ask.words { covers(scope) }
        }
    }

    // MARK: SW2 · YOUR YES COVERS (Figma SW2.1, D18.1a's chooser)

    private func covers(_ scope: ModConsentAsk.Scope) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("YOUR YES COVERS")
                .font(TypeScale.section)
                .tracking(0.4)
                .foregroundStyle(Theme.textSecondary)
                .accessibilityAddTraits(.isHeader)
            Text(ModConsentText.wordsCover)
                .font(.system(size: 13))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if !scope.places.isEmpty {
                chooser(scope)
                if scope.someOnly {
                    places(scope)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                }
            }
            if let note = ModConsentText.coverNote(scope) {
                Text(note)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                    .contentTransition(.opacity)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.overlay(0.035), in: .rect(cornerRadius: 9))
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .easeOut(duration: 0.16), value: scope.someOnly)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Your yes covers")
    }

    /// A radio group of two: ← → with the keyboard, the pill slides 160 ms.
    private func chooser(_ scope: ModConsentAsk.Scope) -> some View {
        HStack(spacing: 2) {
            segment("All projects \u{00B7} \(scope.places.count)", on: !scope.someOnly) { consent.chooseSome(false) }
            segment(scope.someOnly ? "Some \u{00B7} \(scope.ticked.count)" : "Some\u{2026}", on: scope.someOnly) { consent.chooseSome(true) }
        }
        .padding(2)
        .background(Theme.overlay(0.06), in: .rect(cornerRadius: 8))
        .overlay { if ask.focus == .where { RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.coral.opacity(0.7), lineWidth: 1.5) } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Where it may change the words")
    }

    private func segment(_ title: String, on: Bool, pick: @escaping () -> Void) -> some View {
        Button(action: pick) {
            Text(title)
                .font(.system(size: 12.5, weight: on ? .medium : .regular))
                .foregroundStyle(on ? Theme.textPrimary : Theme.textSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .background {
            if on {
                let shape = RoundedRectangle(cornerRadius: 6).fill(Theme.overlay(0.1))
                if reduceMotion { shape } else { shape.matchedGeometryEffect(id: "pill", in: pill) }
            }
        }
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    private func places(_ scope: ModConsentAsk.Scope) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(scope.places) { place in
                let on = scope.ticked.contains(place.id)
                Button { consent.tick(place.id) } label: {
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(on ? Theme.coral : .clear)
                            .strokeBorder(on ? .clear : Theme.textSecondary, lineWidth: 1)
                            .frame(width: 15, height: 15)
                            .overlay { if on { Text("✓").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.onCoral) } }
                        Text(place.name).font(.system(size: 13)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 3)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .overlay {
                    if ask.focus == .place(place.id) { RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.coral.opacity(0.7), lineWidth: 1.5) }
                }
                .help(place.id)
                .accessibilityLabel(place.name)
                .accessibilityAddTraits(on ? [.isToggle, .isSelected] : .isToggle)
            }
        }
        .padding(.top, 2)
    }
}

/// SW2: what the working-words row shows under it: Claude's line with one of the mod's own words, still (never a
/// rolling word on a trust card), and one quiet line.
private struct WordsRowExtra {
    let preview: ModConsentText.WordsPreview?
    /// The line when there is no sample word: its words all come from Coral's ask.
    let line: String?

    init(manifest: PartManifest) {
        preview = ModConsentText.preview(manifest)
        line = preview == nil && manifest.spinner?.ask != nil ? ModConsentText.freshWords : nil
    }
}

/// Claude's working line as it would read: Claude's mark and the word in coral, then Claude's own tail. Plain text in a
/// framed box, one line, the word cut at the box's end: a word can never pass for a line of Coral's card.
private struct WordsPreviewBox: View {
    let word: String

    var body: some View {
        HStack(spacing: 0) {
            Text("\u{273B} \(word)\u{2026}")
                .foregroundStyle(Theme.coralText)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
            Text(" " + ModConsentText.previewTail)
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
        }
        .font(TypeScale.mono(12.5))
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.overlay(0.04), in: .rect(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.popoverHairline, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Claude's line would read: \(word)")
    }
}

/// Offers its content at most `height` and takes only what the content uses, so a short list keeps a short card.
private struct CappedHeight: Layout {
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let offered = min(proposal.height ?? height, height)
        return subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: offered)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

/// One of the card's lists: a heading in small capitals and a row per power, or plain lines for It can't.
private struct ModConsentList: View {
    enum Tone { case can, new, still, cannot }

    let title: String
    var rows: [ModConsentRow] = []
    var lines: [String] = []
    var tone: Tone = .cannot
    /// SW2: shown under the working-words row.
    fileprivate var words: WordsRowExtra?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title)
                .font(TypeScale.section)
                .tracking(0.4)
                .foregroundStyle(headingColor)
                .accessibilityAddTraits(.isHeader)
            ForEach(rows) { row in
                ModConsentRowView(row: row, mark: tone == .new ? Theme.needsText : Theme.textPrimary)
                if row.id == "agents\u{0}spinner", let words {
                    VStack(alignment: .leading, spacing: 6) {
                        if let preview = words.preview { WordsPreviewBox(word: preview.word) }
                        if let line = words.preview?.line ?? words.line {
                            Text(line)
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.textTertiary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    .padding(.leading, 23)
                }
            }
            ForEach(lines, id: \.self) { line in
                HStack(spacing: 10) {
                    Text("–").foregroundStyle(Theme.textTertiary).accessibilityHidden(true)
                    Text(line)
                        .font(.system(size: 13.5))
                        .foregroundStyle(Theme.textPrimary)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(fill, in: .rect(cornerRadius: 9))
        .overlay {
            if tone == .new { RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.needs.opacity(0.45), lineWidth: 1) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title.capitalized)
    }

    private var headingColor: Color {
        switch tone {
        case .can: Theme.doneText
        case .new: Theme.needsText
        case .still, .cannot: Theme.textSecondary
        }
    }

    private var fill: Color {
        tone == .new ? Theme.needs.opacity(0.08) : Theme.overlay(0.035)
    }
}

/// A power: a check, its words (a command in monospace, exactly as it runs), what more it says on the right, and
/// the amber line under it with its own mark, so the warning is never color alone.
private struct ModConsentRowView: View {
    let row: ModConsentRow
    let mark: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("✓").font(.system(size: 13, weight: .semibold)).foregroundStyle(mark).accessibilityHidden(true)
                Text(row.text)
                    .font(row.isCommand ? TypeScale.mono(12.5) : .system(size: 13.5))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                // A domain sits on the right; a command keeps the whole width, its details go under it.
                if !row.isCommand, let detail = row.detail {
                    Text(detail)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            if row.isCommand, row.detail != nil || row.warning != nil {
                HStack(spacing: 6) {
                    if let warning = row.warning { AmberLine(text: warning) }
                    if row.warning != nil, row.detail != nil { Text("·").foregroundStyle(Theme.textTertiary) }
                    if let detail = row.detail {
                        Text(detail)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
                .padding(.leading, 23)
            } else if let warning = row.warning {
                AmberLine(text: warning)
                    .padding(.leading, 23)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel([row.isCommand ? "Runs \(row.text)" : row.text, row.detail, row.warning].compactMap { $0 }.joined(separator: ", "))
    }
}

/// The amber warning under a power: Coral's alert mark and the words, so it is never color alone.
private struct AmberLine: View {
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Icon(.alert, size: 12)
                .foregroundStyle(Theme.needs)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.needsText)
        }
    }
}
