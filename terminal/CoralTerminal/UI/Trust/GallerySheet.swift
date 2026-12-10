import AppKit
import CoralParts
import SwiftUI
import TerminalKit

/// The install card's state (P8.4, Figma D16.8 on page 1750:222, D16.4 1750:1554): from the gallery's link to the
/// person's Install. Nothing of the repo's is in the config folder, and nothing of it runs but Coral's own check's
/// trial, until `install` runs on their press, once the card has armed.
@MainActor @Observable
final class GalleryAsk: Identifiable {
    /// What the card shows once Coral has fetched and checked the commit: only from the files, never from the page.
    struct Summary: Equatable {
        var title: String
        /// "By @dacosta · v2.0 · commit 9e41c07 · goes in the sidebar".
        var line: String
        var rows: [ModConsentRow]
        var cannot: [String]
        /// "Yours stays as it is. This one goes in as port-map-dacosta", one per renamed thing.
        var renamed: [String]
        /// "Replaces v1.0 (same repo)"; nil for a first install.
        var replaces: String?
        /// The code on GitHub at this commit.
        var code: URL?
        /// An update that asks for more (Figma S3): the version kept and the one offered, as the card names them.
        var update: (from: String, to: String)?

        static func == (a: Summary, b: Summary) -> Bool {
            a.title == b.title && a.line == b.line && a.rows == b.rows && a.cannot == b.cannot && a.renamed == b.renamed
                && a.replaces == b.replaces && a.code == b.code && a.update?.from == b.update?.from && a.update?.to == b.update?.to
        }
    }

    enum Phase: Equatable {
        case checking
        case ready(Summary)
        case installing(Summary)
        case refused(words: String, lines: [String])
    }

    let id = UUID()
    let link: GalleryLink
    var phase: Phase = .checking
    var shown = false
    var armedAt: Date?
    var inKeyWindow = true {
        didSet { if inKeyWindow != oldValue { rearm() } }
    }

    @ObservationIgnored var cancel: () -> Void = {}
    @ObservationIgnored var install: () -> Void = {}

    init(link: GalleryLink) { self.link = link }

    var summary: Summary? {
        switch phase {
        case .ready(let summary), .installing(let summary): summary
        default: nil
        }
    }

    var installable: Bool { if case .ready = phase { true } else { false } }

    /// Install answers only once it has been pressable, on screen, in the key window, for the consent card's arm delay.
    var canInstall: Bool {
        guard installable, let armedAt else { return false }
        return Date().timeIntervalSince(armedAt) >= ModConsent.shared.armDelay
    }

    func rearm() { armedAt = shown && installable && inKeyWindow ? Date() : nil }

    #if MAKE_IT_YOURS
    /// The card's words for one install.
    static func summary(of prepared: GalleryInstall.Prepared, places: [String: String]) -> Summary {
        let version = prepared.tag.map { "\($0) · " } ?? ""
        var parts = ["By @\(prepared.repo.owner)", "\(version)commit \(prepared.link.shortCommit)"]
        if prepared.things.count == 1, let only = prepared.things.first, only.kind == .mod, let place = places[only.name] {
            parts.append("goes in \(place)")
        } else {
            let counts = ShareRepo.Contents(mods: prepared.things.filter { $0.kind == .mod }.map(\.name),
                                            layouts: prepared.things.filter { $0.kind == .layout }.map(\.name),
                                            themes: prepared.things.filter { $0.kind == .theme }.map(\.name)).summary
            parts.append(counts)
        }
        let renamed = prepared.things.filter(\.renamed).map {
            "You have a \($0.kind.rawValue) called \($0.name). Yours stays as it is. This one goes in as \($0.installedAs)."
        }
        let replaces = prepared.replacing.map { "Replaces \($0.tag ?? "commit " + String($0.commit.prefix(7))), the version you have" }
        var code = URLComponents()
        code.scheme = "https"
        code.host = "github.com"
        code.path = "/\(prepared.repo.fullName)/tree/\(prepared.link.commit)"
        return Summary(title: PartFinding.plain(prepared.title, limit: 60), line: PartFinding.plain(parts.joined(separator: " · "), limit: 200), rows: prepared.rows,
                       cannot: prepared.rows.isEmpty ? [] : prepared.cannot, renamed: renamed, replaces: replaces, code: code.url)
    }
    #endif
}

/// The install card (Figma D16.8): checking, then It can / It can't with what changes here, then Install. Or, when
/// GitHub's answer or Coral's check stops it, why, a line each. Coral's own card in the trust layer.
struct GallerySheet: View {
    let ask: GalleryAsk

    static let width: CGFloat = 460

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(line)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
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
        .accessibilityLabel(title)
        .onAppear {
            ask.shown = true
            ask.rearm()
        }
        .onDisappear {
            ask.shown = false
            ask.rearm()
        }
        .onChange(of: ask.installable) {
            ask.rearm()
            if case .ready(let summary) = ask.phase {
                NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                     userInfo: [.announcement: "\(summary.title) checked. \(summary.rows.map(\.text).joined(separator: ", "))",
                                                .priority: NSAccessibilityPriorityLevel.high.rawValue])
            }
        }
        .animation(Motion.standard, value: ask.phase)
    }

    private var repoName: String { ask.link.name }

    private var title: String {
        switch ask.phase {
        case .checking: "Install \(repoName)?"
        case .ready(let summary), .installing(let summary):
            summary.update.map { "\(summary.title) \($0.to) wants more" } ?? "Install \(summary.title)?"
        case .refused: "Can't install \(repoName)"
        }
    }

    private var line: String {
        switch ask.phase {
        case .checking: "By @\(ask.link.owner) · commit \(ask.link.shortCommit)"
        case .ready(let summary), .installing(let summary): summary.line
        case .refused: "From the gallery's link for \(ask.link.fullName)"
        }
    }

    @ViewBuilder
    private var content: some View {
        switch ask.phase {
        case .checking:
            ShareBox(title: "CHECKING", tone: .plain) {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Fetching this commit from GitHub and running Coral's check. Nothing of it runs here.")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .ready(let summary), .installing(let summary):
            VStack(alignment: .leading, spacing: 10) {
                let fresh = summary.rows.filter(\.fresh)
                if !fresh.isEmpty {
                    // Figma S3: only what is new, in amber, read first; then what stays.
                    ShareBox(title: "NEW", tone: .fix) {
                        ForEach(fresh) { row in ShareCheck(text: row.text, mono: row.isCommand, detail: row.detail, warning: row.warning) }
                    }
                }
                let still = summary.rows.filter { !$0.fresh }
                if fresh.isEmpty || !still.isEmpty {
                    ShareBox(title: fresh.isEmpty ? "IT CAN" : "STILL", tone: fresh.isEmpty ? .done : .plain) {
                        if summary.rows.isEmpty {
                            ShareCheck(text: "Draw its view. Nothing more.")
                        } else {
                            ForEach(still) { row in
                                ShareCheck(text: row.text, mono: row.isCommand, detail: row.detail, warning: row.warning)
                            }
                        }
                    }
                }
                if !summary.cannot.isEmpty {
                    ShareBox(title: "IT CAN'T", tone: .plain) {
                        ForEach(summary.cannot, id: \.self) { words in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text("–").foregroundStyle(Theme.textTertiary).accessibilityHidden(true)
                                Text(words).font(.system(size: 13.5)).foregroundStyle(Theme.textPrimary)
                            }
                        }
                    }
                }
                if !summary.renamed.isEmpty || summary.replaces != nil {
                    ShareBox(title: "HERE", tone: summary.renamed.isEmpty ? .plain : .fix) {
                        ForEach((summary.replaces.map { [$0] } ?? []) + summary.renamed, id: \.self) { words in
                            Text(words)
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        case .refused(let words, let lines):
            ShareBox(title: "WHY", tone: .danger) {
                Text(PartFinding.plain(words, limit: 400))
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(PartFinding.plain(line, limit: 300))
                        .font(TypeScale.mono(12))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
        }
    }

    @ViewBuilder
    private var footer: some View {
        HStack(spacing: 8) {
            if let code = ask.summary?.code {
                Link("Read its code", destination: code)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.coralText)
                    .tip("Opens this commit on GitHub")
            } else if case .refused = ask.phase, let repo = URL(string: "https://github.com/\(ask.link.fullName)") {
                Link("See it on GitHub", destination: repo)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.coralText)
            }
            Spacer(minLength: 8)
            switch ask.phase {
            case .checking:
                SheetChoiceButton(title: "Cancel", key: "esc", style: .plain, focused: false, action: ask.cancel)
                SheetChoiceButton(title: "Install", key: "⌘↵", style: .coral, focused: false, action: {})
                    .disabled(true)
                    .opacity(0.45)
            case .ready(let summary):
                SheetChoiceButton(title: summary.update.map { "Keep \($0.from)" } ?? "Not now", key: "esc", style: .plain,
                                  focused: false, action: ask.cancel)
                // ⌘↵, never ↵ alone: any web page can open this card, and a ↵ typed for something else must not answer it.
                SheetChoiceButton(title: summary.update == nil ? "Install" : "Update", key: "⌘↵", style: .coral, focused: true,
                                  action: ask.install)
            case .installing:
                ProgressView().controlSize(.small)
            case .refused:
                SheetChoiceButton(title: "Close", key: "esc", style: .plain, focused: true, action: ask.cancel)
            }
        }
    }
}
