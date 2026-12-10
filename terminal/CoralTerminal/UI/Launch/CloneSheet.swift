import SwiftUI

/// A Git link a person pasted to clone (T2.11, Figma K4): an https, ssh or `owner/repo` (GitHub) link, checked strictly
/// because it is typed into their shell. Only plain characters pass, so nothing in it can quote, chain or expand.
struct GitLink: Equatable, Sendable {
    /// What `git clone` gets.
    let url: String
    /// The folder it clones into: the repo's name ("web-app").
    let name: String
    /// "maya-dev/web-app", for the line under the field.
    let shown: String

    static let maxLength = 512

    /// Why a link can't be cloned, in plain words, or nil when it parses.
    enum Problem: Error, Equatable, Sendable {
        case notALink
        /// https://token@github.com/…: the token would land in the shell's history.
        case hasLogin
    }

    static func parse(_ given: String) -> Result<GitLink, Problem> {
        let text = given.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= maxLength else { return .failure(.notALink) }
        let host = "[A-Za-z0-9](?:[A-Za-z0-9.-]{0,251}[A-Za-z0-9])?"
        let segment = "[A-Za-z0-9_][A-Za-z0-9._~-]{0,99}"
        let path = "\(segment)(?:/\(segment)){1,7}"
        // https://github.com/owner/repo(.git)(/)
        if let m = match(text, "^https://(\(host))(?::[0-9]{1,5})?/(\(path))/?$") {
            return link(url: text.hasSuffix("/") ? String(text.dropLast()) : text, path: m[1])
        }
        if text.hasPrefix("https://"), text.contains("@") { return .failure(.hasLogin) }
        // ssh://git@host(:port)/owner/repo(.git)
        if let m = match(text, "^ssh://[A-Za-z0-9][A-Za-z0-9._-]{0,63}@(\(host))(?::[0-9]{1,5})?/(\(path))/?$") {
            return link(url: text.hasSuffix("/") ? String(text.dropLast()) : text, path: m[1])
        }
        // git@github.com:owner/repo(.git)
        if let m = match(text, "^[A-Za-z0-9][A-Za-z0-9._-]{0,63}@(\(host)):(\(path))$") {
            return link(url: text, path: m[1])
        }
        // owner/repo: GitHub, as `gh repo clone` reads it.
        if let m = match(text, "^(\(segment)/\(segment))$") {
            let path = m[0].hasSuffix(".git") ? String(m[0].dropLast(4)) : m[0]
            return link(url: "https://github.com/\(path).git", path: path)
        }
        return .failure(.notALink)
    }

    private static func link(url: String, path: String) -> Result<GitLink, Problem> {
        let trimmed = path.hasSuffix(".git") ? String(path.dropLast(4)) : path
        guard let last = trimmed.split(separator: "/").last.map(String.init), isFolderName(last) else {
            return .failure(.notALink)
        }
        let parts = trimmed.split(separator: "/")
        let shown = parts.suffix(2).joined(separator: "/")
        return .success(GitLink(url: url, name: last, shown: shown))
    }

    /// A name `git clone` may make a folder of: no leading dot or dash, no "..", plain characters only.
    static func isFolderName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 100, !name.hasPrefix("."), !name.hasPrefix("-") else { return false }
        return name.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-").contains($0) }
    }

    /// The groups of `pattern`'s whole match on `text`, or nil.
    private static func match(_ text: String, _ pattern: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let found = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              found.range.length == (text as NSString).length else { return nil }
        return (1..<found.numberOfRanges).compactMap { i in
            Range(found.range(at: i), in: text).map { String(text[$0]) }
        }
    }

    /// The line typed into the Terminal: `git clone -- 'url' 'name'`. Both parts passed `parse`, so they hold no quote;
    /// they are quoted anyway.
    var command: String { "git clone -- '\(url)' '\(name)'" }
}

/// The Add project sheet (⇧⌘O, Figma K4): paste a Git link to clone it into Home's start folder, or open a folder on
/// this Mac. One per window while it shows.
@MainActor
@Observable
final class CloneAsk {
    /// What the field holds.
    var text: String
    /// The folder it clones into: Home's start folder unless changed with Change….
    var parent: String
    /// Said under the field after Clone was pressed and it couldn't.
    var problem: String?

    @ObservationIgnored var clone: (CloneAsk) -> Void = { _ in }
    @ObservationIgnored var openFolder: () -> Void = {}
    @ObservationIgnored var changeParent: () -> Void = {}
    @ObservationIgnored var cancel: () -> Void = {}

    init(text: String, parent: String) {
        self.text = text
        self.parent = parent
    }

    var parsed: Result<GitLink, GitLink.Problem> { GitLink.parse(text) }
    var link: GitLink? { try? parsed.get() }

    /// The line under the field: where it goes, or what is wrong with it.
    var line: String {
        if let problem { return problem }
        switch parsed {
        case .success(let link):
            return "\(link.shown) · clones into \(Project.shownPath((parent as NSString).appendingPathComponent(link.name)))"
        case .failure(.hasLogin): return "Take the login out of the link: it would be kept in the shell's history."
        case .failure(.notALink): return text.isEmpty ? "Clones into \(Project.shownPath(parent))" : "That isn't a Git link."
        }
    }

    var lineIsProblem: Bool {
        if problem != nil { return true }
        if case .failure(let p) = parsed { return !text.isEmpty || p == .hasLogin }
        return false
    }
}

/// Figma K4: "Add a project", the Git link field (filled from the clipboard when it holds one), where it clones to with
/// Change…, then Clone (↵), Open a folder… (⌘O) and Cancel (esc). Coral's own card, down from the top of the canvas.
struct CloneSheet: View {
    @Bindable var ask: CloneAsk
    @FocusState private var fieldFocused: Bool

    static let title = "Add a project"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(Self.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text("Paste a Git link to clone it, or open a folder on this Mac.")
                    .font(TypeScale.body)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            TextField("https://github.com/owner/repo", text: $ask.text)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(Theme.textPrimary)
                .focused($fieldFocused)
                .onSubmit { if ask.link != nil { ask.clone(ask) } }
                .onChange(of: ask.text) { _, _ in ask.problem = nil }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Theme.overlay(0.06), in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(fieldFocused ? Theme.coral.opacity(0.7) : Theme.hairline(0.1), lineWidth: 1))
                .accessibilityLabel("Git link")
            HStack(spacing: 8) {
                Text(ask.line)
                    .font(TypeScale.small)
                    .foregroundStyle(ask.lineIsProblem ? Theme.failure : Theme.textSecondary)
                    .lineLimit(2)
                    .contentTransition(.opacity)
                    .animation(Motion.hover, value: ask.line)
                Spacer(minLength: 0)
                Button("Change…") { ask.changeParent() }
                    .buttonStyle(.plain)
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.coral)
                    .accessibilityLabel("Change where it clones")
            }
            HStack(spacing: 8) {
                SheetChoiceButton(title: "Open a folder…", key: "⌘O", style: .plain, focused: false) { ask.openFolder() }
                Spacer(minLength: 0)
                SheetChoiceButton(title: "Cancel", key: "esc", style: .plain, focused: false) { ask.cancel() }
                SheetChoiceButton(title: "Clone", key: "↵", style: .coral, focused: false) {
                    if ask.link != nil { ask.clone(ask) }
                }
                .opacity(ask.link == nil ? 0.5 : 1)
                .disabled(ask.link == nil)
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 20)
        .frame(width: 520, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 14).fill(Theme.card)
                .shadow(color: Theme.popoverShadow, radius: 18, y: 6)
        }
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.popoverHairline, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel(Self.title)
        .onAppear { fieldFocused = true }
    }
}
