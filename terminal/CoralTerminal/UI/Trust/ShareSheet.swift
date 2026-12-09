import AppKit
import CoralParts
import SwiftUI
import TerminalKit

/// What the share sheet shows (P8.2, Figma D16.1 1750:225, 1750:668, can't share yet 1750:1111), built only from the
/// private copy Coral put together and checked (`PartsTool.prepareShare`): never from what an agent says.
struct ShareSummary: Equatable {
    /// One row of "Goes public": a path or a picture, what it is on the right.
    struct Piece: Equatable, Identifiable {
        var id: String { text }
        let text: String
        let detail: String
        var picture: Data?
    }

    var pieces: [Piece] = []
    /// Keys and tokens, each never whole (`ShareDraft.Secret.shown`).
    var secrets: [ShareDraft.Secret] = []
    /// Every other reason it can't go yet, one line each, as `mods validate` says them.
    var fixes: [String] = []
    /// Coral's check found nothing.
    var checkPassed = false
    /// What the shared mods can do, as the consent card says it to whoever installs it.
    var powers: [ModConsentRow] = []
    var ready: Bool { secrets.isEmpty && fixes.isEmpty && checkPassed }

    /// "mods/pr-board/  3 files": a folder's files as one row; the recipe and the picture with what they are.
    static func pieces(files: [String], previewDrawn: Bool, picture: Data?) -> [Piece] {
        var pieces: [Piece] = []
        var folders: [String: Int] = [:]
        var order: [String] = []
        for file in files {
            let parts = file.split(separator: "/")
            if parts.count >= 3, parts[0] == "mods" {
                let folder = "mods/\(parts[1])/"
                if folders[folder] == nil { order.append(folder) }
                folders[folder, default: 0] += 1
            } else if file == ShareRepo.preview {
                pieces.append(Piece(text: file, detail: previewDrawn ? "drawn by Coral" : "yours", picture: picture))
            } else if file == ShareRepo.recipe {
                pieces.append(Piece(text: file, detail: "your agent's brief"))
            } else {
                order.append(file)
            }
        }
        for text in order {
            let count = folders[text]
            pieces.append(Piece(text: text, detail: count.map { "\($0) file\($0 == 1 ? "" : "s")" } ?? ""))
        }
        // The picture first, then the recipe, then what is shared, as D16.1 lists them.
        return pieces.sorted { rank($0.text) < rank($1.text) }
    }

    private static func rank(_ text: String) -> Int {
        text == ShareRepo.preview ? 0 : text == ShareRepo.recipe ? 1 : 2
    }
}

/// The share sheet's state, from right-click Share… to the push (P8.2). Nothing goes public before `share` runs on
/// the person's own press, and only once the sheet has been on screen for the consent card's arm delay.
@MainActor @Observable
final class ShareAsk: Identifiable {
    enum Phase: Equatable {
        case checking
        case checked(ShareSummary)
        case pushing(ShareSummary)
        case shared(String)
        case failed(String)
    }

    let id = UUID()
    let thing: ShareDraft.Thing
    /// The name the sheet says: the mod's own, or the layout's or theme's file name.
    let name: String
    var phase: Phase = .checking
    /// The repo it will be, `<owner>/coral-<name>`, once `gh` said who is signed in; nil until then.
    var repo: String?
    /// The repo is there already, a share of this person's: Share updates it.
    var updates = false
    /// Whether the sheet is on screen.
    var shown = false
    /// When Share last became pressable with the sheet on screen, or a key was last typed since; Share waits the
    /// consent card's arm delay from here, as Allow does (`ModConsent`).
    var armedAt: Date?

    /// The checked copy that Share pushes, the person `gh` is signed in as and what is at the repo's name now.
    @ObservationIgnored var draft: ShareDraft.Draft?
    @ObservationIgnored var who: SharePush.Who?
    @ObservationIgnored var place: SharePush.Place?
    @ObservationIgnored var tools: SharePush.Tools?
    /// Why `repo` is still nil, once `gh` answered: not signed in, a repo of that name that isn't a share.
    var repoProblem: String?

    /// Who asked, when an agent outside Coral did (`coral-terminal mods share`), as the session host named it.
    var asker: String?
    /// That ask's id, and where its answer goes once (`ShareReply`); nil for the app's own Share….
    @ObservationIgnored var outside: (id: UUID, reply: (ShareReply) -> Void)?

    @ObservationIgnored var cancel: () -> Void = {}
    @ObservationIgnored var share: () -> Void = {}
    @ObservationIgnored var askToFix: () -> Void = {}

    init(thing: ShareDraft.Thing, name: String) {
        self.thing = thing
        self.name = name
    }

    var summary: ShareSummary? {
        switch phase {
        case .checked(let summary), .pushing(let summary): summary
        default: nil
        }
    }

    /// Share would push now if it were armed: checked and ready, with a repo to push to.
    var shareable: Bool {
        guard case .checked(let summary) = phase else { return false }
        return summary.ready && repo != nil
    }

    var canShare: Bool {
        guard shareable, let armedAt else { return false }
        return Date().timeIntervalSince(armedAt) >= ModConsent.shared.armDelay
    }

    /// Whether its window is the key window of the active app. The wait counts only while it is: a sheet an agent
    /// put up while Coral was away never comes forward already armed, so a ↵ meant for something else can't share.
    var inKeyWindow = true {
        didSet { if inKeyWindow != oldValue { rearm() } }
    }

    /// Starts the wait afresh: as Share becomes pressable on screen, on any key typed while it shows, and as its window
    /// becomes key again; stops it while the window isn't key.
    func rearm() { armedAt = shown && shareable && inKeyWindow ? Date() : nil }

    /// The words the agent gets from "Ask your agent to fix": what Coral found, where, with no key in them.
    var fixRequest: String {
        guard let summary else { return "" }
        let keys = summary.secrets.map { "\($0.path):\($0.line): a \($0.kind) (\($0.shown)): take it out" }
        return (["Coral can't share this yet. Fix these, then I'll share it again:"] + keys + summary.fixes.map { "- \($0)" })
            .joined(separator: "\n")
    }
}

/// The share sheet (Figma D16.1): what goes public, what Coral checked, what others will see it can do, and Share.
/// Or, when something stops it, what to fix first, with the agent a press away. Coral's own card in the trust layer.
struct ShareSheet: View {
    let ask: ShareAsk

    static let width: CGFloat = 460

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                // An agent outside Coral asked (Figma D16.5): who, before what.
                if let asker = ask.asker {
                    Text("\(asker) asks")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.coralText)
                        .lineLimit(1)
                }
                Text(title)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(line)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textSecondary)
            }
            content
            footer
        }
        .padding(20)
        .frame(width: Self.width, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 14).fill(Theme.card)
                .shadow(color: Theme.popoverShadow, radius: 18, y: 6)
        }
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.popoverHairline, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel(ask.asker.map { "\($0) asks. \(title)" } ?? title)
        .onAppear {
            ask.shown = true
            ask.rearm()
        }
        .onDisappear {
            ask.shown = false
            ask.rearm()
        }
        // Share arms only once it can be pressed: the wait never runs out while the sheet is still checking.
        .onChange(of: ask.shareable) { ask.rearm() }
        .animation(Motion.standard, value: ask.phase)
    }

    private var name: String { "\(ModConsentText.name(ask.name))" }

    private var blocked: Bool { ask.summary.map { !$0.ready } ?? false }

    private var title: String {
        switch ask.phase {
        case .shared: "Shared \(name)"
        case .failed: "Couldn't share \(name)"
        default: blocked ? "Can't share \(name) yet" : "Share \(name)?"
        }
    }

    private var line: String {
        switch ask.phase {
        case .checking: "Checking it before anything goes public."
        case .pushing: "Pushing with your own gh."
        case .shared: "In Coral's gallery within the hour."
        case .failed: "Nothing more was pushed."
        case .checked: blocked ? "Nothing was pushed." : "Public on GitHub. In Coral's gallery within the hour."
        }
    }

    @ViewBuilder
    private var content: some View {
        switch ask.phase {
        case .checking:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Copying it, looking for keys, running Coral's check")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
            }
            .padding(.vertical, 6)
        case .checked(let summary), .pushing(let summary):
            if summary.ready { readyLists(summary) } else { blockedLists(summary) }
        case .shared(let url):
            ShareBox(title: "ON GITHUB", tone: .done) {
                SharedLink(url: url)
            }
        case .failed(let words):
            ShareBox(title: "WHAT HAPPENED", tone: .fix) {
                Text(words)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
    }

    private func readyLists(_ summary: ShareSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ShareBox(title: "GOES PUBLIC", tone: .plain) {
                HStack {
                    Text(ask.repo.map { "github.com/\($0)" } ?? "Your GitHub · \(ask.thing.repoName)")
                        .font(TypeScale.mono(12.5))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    if ask.repo != nil { ShareChip(text: ask.updates ? "update" : "new repo") }
                }
                if ask.repo == nil, let problem = ask.repoProblem {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Icon(.alert, size: 12).foregroundStyle(Theme.needs).accessibilityHidden(true)
                        Text(problem)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.needsText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                ForEach(summary.pieces) { piece in ShareRow(piece: piece) }
            }
            ShareBox(title: "CHECKED", tone: .done) {
                ShareCheck(text: "Coral's check passed")
                ShareCheck(text: "No tokens or keys in its files")
            }
            ShareBox(title: "OTHERS WILL SEE: IT CAN", tone: .plain) {
                if summary.powers.isEmpty {
                    ShareCheck(text: "Draw its view. Nothing more.")
                } else {
                    ForEach(summary.powers) { row in ShareCheck(text: row.text, mono: row.isCommand, detail: row.detail, warning: row.warning) }
                }
            }
        }
    }

    private func blockedLists(_ summary: ShareSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if !summary.secrets.isEmpty {
                ShareBox(title: "A TOKEN IN ITS FILES", tone: .danger) {
                    ForEach(summary.secrets, id: \.text) { secret in
                        HStack(spacing: 10) {
                            Text("\(PartFinding.plain(secret.path, limit: 160)):\(secret.line)")
                            Spacer(minLength: 8)
                            Text(secret.shown)
                        }
                        .font(TypeScale.mono(12.5))
                        .foregroundStyle(Theme.textPrimary)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("A \(secret.kind) in \(secret.path), line \(secret.line)")
                    }
                    Text("Remove it, then share again. Coral never shares a key.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            if !summary.fixes.isEmpty {
                ShareBox(title: "FIX FIRST", tone: .fix) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(summary.fixes.enumerated()), id: \.offset) { _, fix in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text("–").foregroundStyle(Theme.textTertiary).accessibilityHidden(true)
                                    Text(fix)
                                        .font(.system(size: 13))
                                        .foregroundStyle(Theme.textPrimary)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .textSelection(.enabled)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(maxHeight: 220)
                }
            }
            let passed = [summary.checkPassed ? "Coral's check passed" : nil, summary.secrets.isEmpty ? "No tokens or keys in its files" : nil]
                .compactMap { $0 }
            if !passed.isEmpty {
                ShareBox(title: "CHECKED", tone: .done) {
                    ForEach(passed, id: \.self) { ShareCheck(text: $0) }
                }
            }
        }
    }

    @ViewBuilder
    private var footer: some View {
        HStack(spacing: 8) {
            if case .checked(let summary) = ask.phase, summary.ready {
                Text("Pushed with your own gh.")
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textTertiary)
            }
            Spacer(minLength: 8)
            switch ask.phase {
            case .checking:
                SheetChoiceButton(title: "Not now", key: "esc", style: .plain, focused: false, action: ask.cancel)
            case .checked(let summary):
                if summary.ready {
                    SheetChoiceButton(title: "Not now", key: "esc", style: .plain, focused: false, action: ask.cancel)
                        // Dimmed until gh said where it goes: Share needs a repo to push to.
                    // Asked from outside Coral: ⌘↵, so a stray ↵ never shares.
                    SheetChoiceButton(title: "Share", key: ask.asker == nil ? "↵" : "⌘↵", style: .coral, focused: ask.repo != nil,
                                      action: ask.share)
                        .disabled(ask.repo == nil)
                        .opacity(ask.repo == nil ? 0.45 : 1)
                } else {
                    SheetChoiceButton(title: "Close", key: "esc", style: .plain, focused: false, action: ask.cancel)
                    SheetChoiceButton(title: "Ask your agent to fix", key: "↵", style: .coral, focused: true, action: ask.askToFix)
                }
            case .pushing:
                ProgressView().controlSize(.small)
            case .shared, .failed:
                SheetChoiceButton(title: "Done", key: "↵", style: .coral, focused: true, action: ask.cancel)
            }
        }
    }
}

/// The shared repo's address: opens in the browser on click, with Copy beside it. Only a github.com address is a
/// link; anything else stays plain, selectable text.
private struct SharedLink: View {
    let url: String
    @State private var hovering = false

    private var destination: URL? {
        guard let link = URL(string: url), link.scheme == "https", link.host == "github.com" else { return nil }
        return link
    }

    var body: some View {
        HStack(spacing: 8) {
            if let destination {
                Link(destination: destination) {
                    Text(url)
                        .font(TypeScale.mono(12.5))
                        .foregroundStyle(Theme.coralText)
                        .underline(hovering)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .onHover { over in
                    withAnimation(Motion.hover) { hovering = over }
                    if over { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                }
                .tip("Open on GitHub")
            } else {
                Text(url)
                    .font(TypeScale.mono(12.5))
                    .foregroundStyle(Theme.textPrimary)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 4)
            CopyButton(text: url, tip: "Copy the link")
        }
    }
}

/// A titled box of the sheet: a heading in small capitals over its rows, tinted for what it says.
struct ShareBox<Content: View>: View {
    enum Tone { case plain, done, fix, danger }

    let title: String
    let tone: Tone
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(TypeScale.section)
                .tracking(0.4)
                .foregroundStyle(heading)
                .accessibilityAddTraits(.isHeader)
            content
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(fill, in: .rect(cornerRadius: 9))
        .overlay {
            if let edge { RoundedRectangle(cornerRadius: 9).strokeBorder(edge, lineWidth: 1) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title.capitalized)
    }

    private var heading: Color {
        switch tone {
        case .plain: Theme.textSecondary
        case .done: Theme.doneText
        case .fix: Theme.needsText
        case .danger: Theme.failure
        }
    }

    private var fill: Color {
        switch tone {
        case .plain, .done: Theme.overlay(0.035)
        case .fix: Theme.needs.opacity(0.08)
        case .danger: Theme.failure.opacity(0.08)
        }
    }

    private var edge: Color? {
        switch tone {
        case .plain, .done: nil
        case .fix: Theme.needs.opacity(0.45)
        case .danger: Theme.failure.opacity(0.45)
        }
    }
}

/// A line of "Goes public": the picture as a thumbnail, a path in monospace, what it is on the right.
private struct ShareRow: View {
    let piece: ShareSummary.Piece

    var body: some View {
        HStack(spacing: 10) {
            if let data = piece.picture, let image = NSImage(data: data) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    // The top of the picture (a pane's title and first rows); a tall one's middle is often empty.
                    .frame(width: 34, height: 22, alignment: .top)
                    .clipShape(.rect(cornerRadius: 4))
                    .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.hairline(0.08), lineWidth: 1) }
                    .accessibilityHidden(true)
            }
            Text(piece.text)
                .font(TypeScale.mono(12.5))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Text(piece.detail)
                .font(.system(size: 12))
                .foregroundStyle(Theme.textTertiary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A check and its words; a command in monospace; a quiet detail on the right and an amber line under it.
struct ShareCheck: View {
    let text: String
    var mono = false
    var detail: String?
    var warning: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("✓").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textPrimary).accessibilityHidden(true)
                Text(text)
                    .font(mono ? TypeScale.mono(12.5) : .system(size: 13.5))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                // Beside plain words; a command keeps the whole width and its detail goes under it.
                if !mono, let detail {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            if mono, let detail {
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.leading, 23)
            }
            if let warning {
                HStack(spacing: 6) {
                    Icon(.alert, size: 12).foregroundStyle(Theme.needs).accessibilityHidden(true)
                    Text(warning)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.needsText)
                }
                .padding(.leading, 23)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// "new repo" or "update", beside the repo.
private struct ShareChip: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Theme.overlay(0.06), in: .capsule)
    }
}

#if DEBUG
/// The sample sheets of `-SampleShare` (renders only): the PR board of the consent card's sample, ready to share, or
/// stopped by a token and a small picture. Its buttons only put it away.
@MainActor
enum ShareSample {
    static func ask(_ kind: String) -> ShareAsk? {
        let ask = ShareAsk(thing: .mod("pr-board"), name: "PR board")
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 68, pixelsHigh: 44, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        if let rep {
            for x in 0..<68 { for y in 0..<44 { rep.setColor(Palette.samplePicture(x: x, y: y), atX: x, y: y) } }
        }
        let picture = rep?.representation(using: .png, properties: [:])
        let pieces = ShareSummary.pieces(files: ["RECIPE.md", "mods/pr-board/mod.json", "mods/pr-board/view.tsx", "mods/pr-board/sample/prs.json",
                                                 "preview.png"], previewDrawn: true, picture: picture)
        let manifest = try? PartManifest.read(Data(#"""
        { "id": "pr-board", "name": "PR board", "kind": "mod", "version": "1.0.0", "api": 1,
          "powers": { "runs": [{ "argv": ["gh", "pr", "list", "--json", "number,title"], "every": "60s" }], "reads": ["git"] } }
        """#.utf8))
        let powers = manifest.map { ModConsentText.rows($0, programs: [:]) } ?? []
        switch kind {
        case "checking":
            break
        case "ready":
            ask.repo = "mira/coral-pr-board"
            ask.phase = .checked(ShareSummary(pieces: pieces, checkPassed: true, powers: powers))
        case "noGh":
            ask.repoProblem = SharePush.Failure.notSignedIn.words
            ask.phase = .checked(ShareSummary(pieces: pieces, checkPassed: true, powers: powers))
        case "blocked":
            ask.phase = .checked(ShareSummary(pieces: pieces,
                                              secrets: [ShareDraft.Secret(path: "mods/pr-board/view.tsx", line: 12, kind: "GitHub token", shown: "ghp_•••3f9a")],
                                              fixes: ["preview.png: is 200×120; each side is 320 to 4096 pixels"], checkPassed: true, powers: powers))
        case "shared":
            ask.phase = .shared("https://github.com/mira/coral-pr-board")
        default:
            return nil
        }
        return ask
    }
}
#endif
