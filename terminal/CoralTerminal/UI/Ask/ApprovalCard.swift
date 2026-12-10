import CoralKit
import SwiftUI

// A1 to A4, A6 and A7: an agent wants to do something. Deny is the solid button (the safe choice), then
// Allow, then "Always" when the agent offers it, named for exactly what it covers.

/// Deny, Allow and Always with their keys.
struct ApprovalActions: View {
    let state: AskCardState
    var denyTitle = "Deny"
    var allowTitle = "Allow"
    var allowChoice: PermissionChoice = .allowOnce
    /// The "Always" button's whole title; nil hides it.
    var alwaysTitle: String?
    var hint: String?

    @Environment(\.askAct) private var act

    var body: some View {
        HStack(spacing: 10) {
            AskButton(title: denyTitle, key: "⌘⌫", role: .primary) { act { state.decide(.deny) } }
            AskButton(title: allowTitle, key: "⌘↵") { act { state.decide(allowChoice) } }
            if let alwaysTitle {
                AskButton(title: alwaysTitle, key: "⌥⌘↵") { act { state.decide(.always) } }
            }
            if let hint { AskHint(hint) }
        }
    }
}

/// A1.
struct CommandCard: View {
    let state: AskCardState
    let permission: QueueItem.Permission
    let agent: AskAgent

    /// Past this the command scrolls inside its box. It wraps, so nothing hides off to the side.
    static let maxCommandHeight: CGFloat = 180

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            AskHeader(agent: agent, title: "\(agent.name) wants to run a command")
            AskCodeBox(text: permission.detail ?? permission.title, maxHeight: Self.maxCommandHeight, wraps: true)
            if let line = Self.reason(permission) { AskLine(line) }
            ApprovalActions(state: state, alwaysTitle: permission.alwaysLabel)
        }
    }

    /// "Runs the search tests with coverage. In core-api · wt/search-p95."
    static func reason(_ p: QueueItem.Permission) -> String? {
        let place = [p.folder, p.branch].compactMap { $0 }.joined(separator: " · ")
        let parts = [p.reason, place.isEmpty ? nil : "In \(place)."].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

/// A2 (Figma "A2 cases", 739:2230): the change with the file's own line numbers. Five lines or fewer show whole;
/// more fold to the first five with how much is left and where; ⌥D opens every place in a box capped at 300 pt that
/// scrolls inside, so Deny and Allow never leave the screen. A patch lists its files (the first one open); past
/// Coral's island limits the card only lists them. A delete shows no diff, only the file and whether git can bring it
/// back.
struct FileChangeCard: View {
    let state: AskCardState
    let change: FileChangeAsk
    let agent: AskAgent

    @Environment(\.askAct) private var act
    @Environment(\.chatStaticRender) private var isStatic
    /// Files of a patch opened by a click (the first starts open).
    @State private var opened: Set<String> = []
    @State private var closed: Set<String> = []
    /// Unchanged runs between two places, opened by a click.
    @State private var openGaps: Set<String> = []

    static let foldedLines = 5
    /// The open diff's height (A2.3): past it the diff scrolls inside its box.
    static let maxDiffHeight: CGFloat = 300
    /// Files a too-big change lists before "and 9 more".
    static let listedFiles = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            AskHeader(agent: agent, title: "\(agent.name) wants to \(change.verb) \(change.file)", tags: tags)
            if change.action == .delete, change.files.count == 1 {
                EmptyView()
            } else if change.tooBig {
                tooBigBox
            } else if change.files.count > 1 {
                filesBox
            } else if let file = change.files.first {
                fileBox(file)
            }
            if let note = change.note ?? (change.tooBig ? Self.tooBigNote : nil) {
                Text(note)
                    .font(AskStyle.bodyFont)
                    .foregroundStyle(AskStyle.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ApprovalActions(state: state, alwaysTitle: change.alwaysTitle)
        }
        .animation(.snappy(duration: 0.22), value: state.diffExpanded)
    }

    static let tooBigNote = "Too long to read here. The review opens in its own window, files on the left."

    private var tags: [AskTag] {
        let counts = AskTag(text: ChangeSet.counts(added: change.added, removed: change.removed))
        guard change.files.count == 1, let file = change.files.first else { return [counts] }
        let lines = { (n: Int) in AskTag(text: n == 1 ? "1 line" : "\(n) lines") }
        switch change.action {
        case .create: return [AskTag(text: "New", style: .new), lines(file.added)]
        case .delete:
            return file.removed > 0 ? [AskTag(text: "Deleted", style: .production), lines(file.removed)]
                : [AskTag(text: "Deleted", style: .production)]
        case .rewrite: return [AskTag(text: "Whole file"), counts]
        default: return [counts]
        }
    }

    // MARK: One file

    private func fileBox(_ file: ChangedFile) -> some View {
        let total = file.hunks.reduce(0) { $0 + $1.lines.count }
        let folds = total > Self.foldedLines && Self.foldNote(file) == nil
        let fullTitle = change.action == .create ? "Full file" : "Full diff"
        return box(label: file.path) {
            if folds { foldButton(open: state.diffExpanded, closedTitle: fullTitle) }
        } content: {
            if let note = Self.foldNote(file) {
                quiet(note)
            } else if state.diffExpanded || !folds {
                diffRows(file, folded: false)
            } else {
                diffRows(file, folded: true)
            }
        }
    }

    // MARK: Several files (a patch)

    private var filesBox: some View {
        box(label: "\(change.files.count) files") {
            foldButton(open: state.diffExpanded, closedTitle: "Full diff")
        } content: {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(change.files.enumerated()), id: \.element.path) { i, file in
                    let open = isOpen(file, first: i == 0)
                    fileRow(file, open: open)
                    if open {
                        Group {
                            if let note = Self.foldNote(file) {
                                quiet(note)
                            } else if file.status != .deleted {
                                diffRows(file, folded: !state.diffExpanded)
                            }
                        }
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
            }
        }
    }

    /// What a file shows instead of its lines: a binary file its size; a lockfile or generated file stays folded
    /// (it's noise, and can be thousands of lines), as in Coral's island.
    static func foldNote(_ file: ChangedFile) -> String? {
        switch file.fold {
        case .binary(let size): "Binary file \u{00B7} \(size)"
        case .lockfile: "Lockfile, folded \u{00B7} \(file.counts)"
        case .generated: "Generated file, folded \u{00B7} \(file.counts)"
        case .unshown: "Too large to show \u{00B7} \(file.counts)"
        case .large, .none: nil
        }
    }

    private func isOpen(_ file: ChangedFile, first: Bool) -> Bool {
        if state.diffExpanded { return !closed.contains(file.path) }
        return opened.contains(file.path) || (first && !closed.contains(file.path))
    }

    private func fileRow(_ file: ChangedFile, open: Bool) -> some View {
        HStack(spacing: 8) {
            Icon(.arrowRight, size: 11, lineWidth: 1.75)
                .foregroundStyle(AskStyle.tertiary)
                .rotationEffect(.degrees(open ? 90 : 0))
            Text(Self.rowPath(file))
                .font(AskStyle.mono())
                .foregroundStyle(AskStyle.primary)
                .lineLimit(1)
                .truncationMode(.middle)
            if let tag = Self.statusTag(file) { tag }
            Spacer(minLength: 8)
            Text(Self.rowCounts(file))
                .font(AskStyle.mono())
                .foregroundStyle(file.status == .deleted ? AskStyle.diffRemoved : AskStyle.secondary)
                .monospacedDigit()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .contentShape(.rect)
        .onTapGesture {
            act {
                withAnimation(.snappy(duration: 0.22)) {
                    if open {
                        closed.insert(file.path)
                        opened.remove(file.path)
                    } else {
                        opened.insert(file.path)
                        closed.remove(file.path)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(file.path), \(Self.rowCounts(file))")
        .accessibilityValue(open ? "Open" : "Closed")
        .accessibilityAddTraits(.isButton)
    }

    static func rowPath(_ file: ChangedFile) -> String {
        if case .moved(let from) = file.status { return "\(from) \u{2192} \(file.path)" }
        return file.path
    }

    static func statusTag(_ file: ChangedFile) -> AskTag? {
        switch file.status {
        case .added: AskTag(text: "New", style: .new)
        case .deleted: AskTag(text: "Deleted", style: .production)
        case .moved: AskTag(text: "Moved")
        case .modified: nil
        }
    }

    static func rowCounts(_ file: ChangedFile) -> String {
        if case .binary(let size) = file.fold { return size }
        return file.counts
    }

    // MARK: Too big for the card (A2.5)

    private var tooBigBox: some View {
        let sorted = change.files.enumerated().sorted { a, b in
            let fa = Self.isFolded(a.element), fb = Self.isFolded(b.element)
            if fa != fb { return !fa }
            let ca = a.element.added + a.element.removed, cb = b.element.added + b.element.removed
            return ca != cb ? ca > cb : a.offset < b.offset
        }.map(\.element)
        let shown = state.diffExpanded ? sorted : Array(sorted.prefix(Self.listedFiles))
        let rest = sorted.dropFirst(shown.count)
        let label = change.files.count == 1 ? change.files[0].path : "\(change.files.count) files"
        return box(label: label) {
            foldButton(open: state.diffExpanded, closedTitle: "All files")
        } content: {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(shown, id: \.path) { file in
                    HStack(spacing: 8) {
                        Text(Self.rowPath(file))
                            .font(AskStyle.mono())
                            .foregroundStyle(AskStyle.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let tag = Self.statusTag(file) { tag }
                        Spacer(minLength: 8)
                        Text(Self.rowCounts(file))
                            .font(AskStyle.mono())
                            .foregroundStyle(AskStyle.secondary)
                            .monospacedDigit()
                    }
                    .accessibilityElement(children: .combine)
                }
                if !rest.isEmpty { quiet(Self.moreLine(Array(rest))) }
            }
            .padding(.horizontal, 14)
        }
    }

    static func isFolded(_ file: ChangedFile) -> Bool {
        if case .none = file.fold { false } else { true }
    }

    /// "and 9 more · package-lock.json folded (lockfile)".
    static func moreLine(_ rest: [ChangedFile]) -> String {
        var line = "and \(rest.count) more"
        let folded = rest.compactMap { file -> String? in
            switch file.fold {
            case .lockfile: "\(file.name) folded (lockfile)"
            case .generated: "\(file.name) folded (generated)"
            default: nil
            }
        }
        if let first = folded.first { line += " \u{00B7} " + first + (folded.count > 1 ? " and \(folded.count - 1) more" : "") }
        return line
    }

    // MARK: The diff

    /// A file's places as rows. Folded: the first `foldedLines` lines, then "19 more lines in 3 places". Open:
    /// every place with its "Line 118 · function clean()" header, unchanged runs between them folded until clicked.
    @ViewBuilder private func diffRows(_ file: ChangedFile, folded: Bool) -> some View {
        let rows = Self.rows(file, folded: folded, openGaps: openGaps)
        if folded || isStatic {
            VStack(alignment: .leading, spacing: 0) { rowViews(rows) }
        } else {
            // Lazy inside its own scroll: only the rows in view are made. Its height comes from the rows, never from
            // measuring them all.
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 0) { rowViews(rows) }
            }
            .frame(height: min(Self.height(of: rows), Self.maxDiffHeight))
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    /// The rows' height as drawn: a code line 18 pt, a header, a folded run or a count line about 20.
    static func height(of rows: [Row]) -> CGFloat {
        rows.reduce(0) { sum, row in
            if case .line = row.kind { return sum + 18 }
            return sum + 20
        }
    }

    @ViewBuilder private func rowViews(_ rows: [Row]) -> some View {
        ForEach(rows) { row in
            switch row.kind {
            case .header(let text):
                Text(text)
                    .font(.system(size: 11))
                    .foregroundStyle(AskStyle.tertiary)
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .frame(height: 20, alignment: .bottomLeading)
            case .line(let line):
                CardDiffLine(line: line)
            case .gap(let key, let count):
                gapRow(key: key, count: count)
            case .more(let text):
                quiet(text).frame(height: 20, alignment: .leading)
            }
        }
    }

    private func gapRow(key: String, count: Int) -> some View {
        Button {
            act { withAnimation(.snappy(duration: 0.22)) { _ = openGaps.insert(key) } }
        } label: {
            Text("\u{22EF} \(count) unchanged \(count == 1 ? "line" : "lines")")
                .font(.system(size: 11))
                .foregroundStyle(AskStyle.tertiary)
                .frame(maxWidth: .infinity)
                .frame(height: 20)
                .contentShape(.rect)
        }
        .buttonStyle(AskPressStyle())
        .accessibilityHint("Shows the unchanged lines")
    }

    /// One row of the diff box.
    struct Row: Identifiable {
        enum Kind {
            case header(String)
            case line(DiffLine)
            case gap(key: String, count: Int)
            case more(String)
        }

        var id: String
        var kind: Kind
    }

    /// The rows for `file`. Pure, for the tests.
    static func rows(_ file: ChangedFile, folded: Bool, openGaps: Set<String>) -> [Row] {
        var out: [Row] = []
        let hunks = file.hunks
        if folded {
            var left = foldedLines
            for line in hunks.first?.lines.prefix(left) ?? [] {
                out.append(Row(id: "l\(out.count)", kind: .line(line)))
                left -= 1
            }
            if let header = hunks.first?.header, !header.isEmpty {
                out.insert(Row(id: "h0", kind: .header(header)), at: 0)
            }
            let total = hunks.reduce(0) { $0 + $1.lines.count }
            let more = total - (foldedLines - left)
            if more > 0 {
                let places = hunks.count > 1 ? " in \(hunks.count) places" : ""
                out.append(Row(id: "more", kind: .more("\u{22EF} \(more) more \(more == 1 ? "line" : "lines")\(places)")))
            }
            return out
        }
        for (s, segment) in file.segments.enumerated() {
            switch segment {
            case .hunk(let hunk):
                if !hunk.header.isEmpty { out.append(Row(id: "h\(s)", kind: .header(hunk.header))) }
                for (i, line) in hunk.lines.enumerated() { out.append(Row(id: "s\(s)l\(i)", kind: .line(line))) }
            case .gap(let lines):
                let key = "g\(s)"
                if openGaps.contains(key) {
                    for (i, line) in lines.enumerated() { out.append(Row(id: "s\(s)l\(i)", kind: .line(line))) }
                } else {
                    out.append(Row(id: key, kind: .gap(key: key, count: lines.count)))
                }
            }
        }
        return out
    }

    // MARK: Pieces

    private func box<Trailing: View, Content: View>(label: String, @ViewBuilder trailing: () -> Trailing,
                                                    @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(label)
                    .font(.system(size: 12))
                    .foregroundStyle(AskStyle.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                trailing()
            }
            .padding(.horizontal, 14)
            .padding(.top, 7)
            .padding(.bottom, 4)
            content()
                .padding(.bottom, 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AskStyle.overlay(0.06), in: .rect(cornerRadius: 10, style: .continuous))
        .clipShape(.rect(cornerRadius: 10, style: .continuous))
    }

    private func foldButton(open: Bool, closedTitle: String) -> some View {
        Button { act { state.toggleDiff() } } label: {
            HStack(spacing: 6) {
                Text(open ? "Show less" : closedTitle)
                    .font(AskStyle.labelFont)
                    .foregroundStyle(AskStyle.secondary)
                    .contentTransition(.opacity)
                AskKeycap(text: "\u{2325}D")
            }
            .contentShape(.rect)
        }
        .buttonStyle(AskPressStyle())
    }

    private func quiet(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(AskStyle.tertiary)
            .padding(.horizontal, 14)
    }
}

/// One line of the card's diff: its number in the file (the new one; the old one for a removed line), the sign,
/// and the code on one line on its tint, the changed characters stronger. Long lines run on; the box scrolls
/// sideways.
private struct CardDiffLine: View {
    let line: DiffLine

    var body: some View {
        let (sign, color) = DiffCode.sign(line.kind)
        HStack(spacing: 0) {
            Text((line.new ?? line.old).map(String.init) ?? "")
                .font(AskStyle.mono())
                .foregroundStyle(AskStyle.tertiary)
                .monospacedDigit()
                .frame(minWidth: 26, alignment: .trailing)
                .padding(.trailing, 8)
            Text(sign)
                .font(AskStyle.mono())
                .foregroundStyle(color)
                .frame(width: 12, alignment: .leading)
            Text(DiffCode.attributed(line))
                .font(AskStyle.mono())
                .foregroundStyle(line.kind == .context ? AskStyle.secondary : AskStyle.primary)
                .lineLimit(1)
                .fixedSize()
            Spacer(minLength: 14)
        }
        .padding(.leading, 6)
        .frame(height: 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DiffCode.fill(line.kind))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.spoken(line))
    }

    static func spoken(_ line: DiffLine) -> String {
        let number = (line.new ?? line.old).map { "line \($0), " } ?? ""
        switch line.kind {
        case .added: return number + "added: " + line.text
        case .removed: return number + "removed: " + line.text
        case .context: return number + line.text
        }
    }
}

/// A3: the address with its site in bold.
struct WebsiteCard: View {
    let state: AskCardState
    let permission: QueueItem.Permission
    let agent: AskAgent

    var body: some View {
        let (host, rest) = Self.split(permission.detail ?? permission.title)
        VStack(alignment: .leading, spacing: 12) {
            AskHeader(agent: agent, title: "\(agent.name) wants to open a page")
            HStack(spacing: 8) {
                Text(host)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AskStyle.primary)
                    .layoutPriority(1)
                Text(rest)
                    .font(.system(size: 14))
                    .foregroundStyle(AskStyle.secondary)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .askSurface(radius: 9)
            if let reason = permission.reason { AskLine(reason) }
            ApprovalActions(state: state, alwaysTitle: permission.alwaysLabel)
        }
    }

    /// "https://supabase.com/docs/x?y" → ("supabase.com", "/docs/x?y"). Any other scheme stays in front
    /// ("http://example.com") and a port that isn't the scheme's own stays after ("example.com:8443").
    static func split(_ address: String) -> (host: String, rest: String) {
        guard let url = URL(string: address), let name = url.host(), let scheme = url.scheme?.lowercased()
        else { return (address, "") }
        var host = scheme == "https" ? name : "\(scheme)://\(name)"
        let defaultPort = ["https": 443, "http": 80][scheme]
        if let port = url.port, port != defaultPort { host += ":\(port)" }
        var rest = url.path()
        if let query = url.query() { rest += "?" + query }
        return (host, rest == "/" ? "" : rest)
    }
}

/// A4: an MCP tool's input as named fields. A production target gets the tag and never "Always".
struct ToolCard: View {
    let state: AskCardState
    let tool: ToolAsk
    let agent: AskAgent

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            AskHeader(agent: agent, title: "\(agent.name) wants to use \(tool.server)",
                      tag: tool.production ? AskTag(text: "Production", style: .production) : nil)
            Text(tool.tool)
                .font(AskStyle.mono(13))
                .foregroundStyle(AskStyle.secondary)
            if !tool.fields.isEmpty {
                AskRows(rows: tool.fields.enumerated().map { i, f in
                    AskRow(id: i, label: f.label, value: f.value, mono: f.mono)
                })
            }
            if let code = tool.code {
                AskCodeBox(label: code.label, text: AttributedString(code.text)) {
                    if let note = code.note {
                        Text(note)
                            .font(AskStyle.labelFont)
                            .foregroundStyle(AskStyle.secondary)
                    }
                }
            }
            ApprovalActions(state: state, allowTitle: "Allow once",
                            alwaysTitle: tool.production ? nil : tool.alwaysTitle,
                            hint: tool.production ? "No \"Always\" on production" : nil)
        }
    }
}

/// A6: auto mode blocked a call. Allowing retries that one call.
struct AutoModeCard: View {
    let state: AskCardState
    let permission: QueueItem.Permission
    let agent: AskAgent

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            AskHeader(agent: agent, title: "Auto mode stopped \(agent.name)")
            AskCodeBox(text: permission.detail ?? permission.title, maxHeight: CommandCard.maxCommandHeight, wraps: true)
            if let reason = permission.reason { AskLine("Why: \(reason)") }
            ApprovalActions(state: state, denyTitle: "Keep it stopped", allowTitle: "Allow once")
        }
    }
}

/// A7: Codex wants folders or network beyond its sandbox, for this task only.
struct MoreAccessCard: View {
    let state: AskCardState
    let access: MoreAccessAsk
    let agent: AskAgent

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            AskHeader(agent: agent, title: "\(agent.name) wants more access")
            AskRows(rows: access.rows.enumerated().map { i, r in AskRow(id: i, label: r.label, value: r.value, mono: true) })
            AskLine(access.reason)
            ApprovalActions(state: state, allowTitle: "Allow for this task", allowChoice: .allowForTask)
        }
    }
}

/// Q7: a secret question, answered in a macOS secure field (Secure Input is on while it has focus, so other
/// apps can't read the keys). The value lives only in this view's state until Send or until the card goes,
/// then it is dropped; the answer keeps only its length. Dots only, no reveal: screens get shared. "Type it in
/// Terminal" stays for the agent's own screen.
struct SecretCard: View {
    let state: AskCardState
    let ask: SecretAsk
    let agent: AskAgent

    @Environment(\.askAct) private var act
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var value = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            AskHeader(agent: agent, title: "\(agent.name) needs a secret", elsewhere: false)
            Text(ask.question)
                .font(AskStyle.questionFont)
                .foregroundStyle(AskStyle.primary)
                .fixedSize(horizontal: false, vertical: true)
            field
            AskLine("Only \(agent.kind.displayName) gets it. Never saved or shown, and it stays on this Mac.")
            HStack(spacing: 8) {
                AskButton(title: "Send", key: "↵", role: .primary) { send() }
                    .disabled(value.isEmpty)
                    .opacity(value.isEmpty ? 0.45 : 1)
                AskButton(title: "Type it in Terminal", key: "⌘E") {
                    value = ""
                    state.flipToTerminal()
                }
            }
            .animation(AskStyle.motion(reduceMotion), value: value.isEmpty)
        }
        .onAppear { focused = true }
        .onDisappear { value = "" }
    }

    private var field: some View {
        HStack(spacing: 10) {
            Icon(.lockPassword, size: 16)
                .foregroundStyle(AskStyle.tertiary)
            SecureField("Paste or type it", text: $value)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .focused($focused)
                .onSubmit(send)
            Text(value.isEmpty ? "Secure input" : "\(value.count) characters")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(AskStyle.tertiary)
                .monospacedDigit()
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(AskStyle.overlay(0.05), in: .rect(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(focused ? AskStyle.coral.opacity(0.6) : AskStyle.overlay(0.08), lineWidth: 1)
        }
        .animation(AskStyle.motion(reduceMotion), value: focused)
    }

    private func send() {
        guard !value.isEmpty else { return }
        let given = value
        value = ""
        act { state.sendSecret(given) }
    }
}
