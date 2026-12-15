import SwiftUI

/// What the drawer can do with an entry beyond showing it (set by the window): both scrub first (`PreviewScrub`).
struct PreviewDrawerActions {
    /// The text to copy or send, made with the window's scrub (`PreviewScrub` with the project's .env values).
    typealias Make = @MainActor (_ scrub: (String) -> String) -> String
    /// Copy as cURL, or a console line: onto the clipboard.
    var copy: (@escaping Make) -> Void
    /// To the tab's agent as its own message; nil where there is no agent.
    var send: ((@escaping Make) -> Void)?
    var agentName: String?

    @MainActor static let inert = PreviewDrawerActions(copy: { _ in }, send: nil, agentName: nil)
}

/// The Network and Console drawer under the page (T5.21 phase 3, Figma S3): the page's requests and console lines,
/// a failed row opening into its response and timing, Copy as cURL, and Send to the agent.
struct PreviewDrawer: View {
    let model: PreviewModel
    let actions: PreviewDrawerActions

    enum Filter: String, CaseIterable { case all, failed, fetch }
    enum Level: String, CaseIterable { case all, errors, warnings }

    @State private var filter: Filter = .all
    @State private var level: Level = .all
    /// What the person adds to a row's Send: it goes first in the message.
    @State private var note = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var log: PreviewLog { model.log }

    /// The note before the row's text; nothing when it's empty.
    private func withNote(_ text: String) -> String {
        let words = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty ? text : words + "\n\n" + text
    }

    /// A note to send with the row (optional); Return sends.
    private func noteField(_ send: @escaping () -> Void) -> some View {
        TextField("Add a note (optional)", text: $note)
            .textFieldStyle(.plain)
            .font(TypeScale.small)
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 8)
            .frame(maxWidth: 360, minHeight: 26)
            .background(Theme.overlay(0.05), in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.hairline(0.08)))
            .onSubmit(send)
            .accessibilityLabel("Note to send with it")
    }

    var body: some View {
        VStack(spacing: 0) {
            bar
                .frame(height: 38)
            Rectangle().fill(Theme.canvasHairline).frame(height: 1)
            switch model.drawerTab {
            case .network: network
            case .console: console
            }
        }
        .background(Theme.canvas)
        .onChange(of: model.drawerTab) { _, _ in model.drawerRow = nil }
        .onChange(of: model.drawerRow) { _, _ in note = "" }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Network and Console")
    }

    // MARK: Bar

    private var bar: some View {
        HStack(spacing: 6) {
            tab(.network, title: "Network", count: "\(log.requests.count)", alert: false)
            tab(.console, title: "Console",
                count: log.errorCount > 0 ? (log.errorCount == 1 ? "1 error" : "\(log.errorCount) errors") : "\(log.lines.count)",
                alert: log.errorCount > 0)
            Rectangle().fill(Theme.hairline(0.1)).frame(width: 1, height: 16).padding(.horizontal, 4)
            switch model.drawerTab {
            case .network:
                chip("All", on: filter == .all) { filter = .all }
                chip(log.failedCount > 0 ? "Failed \(log.failedCount)" : "Failed", on: filter == .failed, alert: log.failedCount > 0) { filter = .failed }
                chip("Fetch", on: filter == .fetch) { filter = .fetch }
            case .console:
                chip("All", on: level == .all) { level = .all }
                chip("Errors", on: level == .errors, alert: log.errorCount > 0) { level = .errors }
                chip("Warnings", on: level == .warnings) { level = .warnings }
            }
            Spacer(minLength: 8)
            if log.dropped > 0 {
                Text("Older lines let go")
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textTertiary)
                    .help("Coral keeps the last \(PreviewLog.maxRequests) requests and \(PreviewLog.maxLines) console lines")
            }
            Button {
                withAnimation(Motion.standard) {
                    log.clear()
                    model.drawerRow = nil
                }
            } label: {
                HStack(spacing: 4) {
                    Icon(.trash, size: 13)
                    Text("Clear")
                }
                .font(TypeScale.small)
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 6)
                .frame(height: 24)
                .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .tip("Clear the log")
        }
        .padding(.horizontal, 10)
    }

    private func tab(_ tab: PreviewModel.DrawerTab, title: String, count: String, alert: Bool) -> some View {
        let on = model.drawerTab == tab
        return Button {
            withAnimation(Motion.hover) { model.drawerTab = tab }
        } label: {
            HStack(spacing: 6) {
                Text(title).foregroundStyle(on ? Theme.textPrimary : Theme.textSecondary)
                Text(count)
                    .foregroundStyle(alert ? Theme.failure : Theme.textTertiary)
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
            .font(TypeScale.caption.weight(.medium))
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(on ? Theme.overlay(0.08) : .clear, in: .rect(cornerRadius: 6))
            .contentShape(.rect(cornerRadius: 6))
        }
        .buttonStyle(PressStyle())
        .animation(Motion.hover, value: count)
        .accessibilityLabel("\(title), \(count)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func chip(_ title: String, on: Bool, alert: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(Motion.hover) {
                action()
                model.drawerRow = nil
            }
        } label: {
            Text(title)
                .font(TypeScale.small.weight(.medium))
                .foregroundStyle(on ? (alert ? Theme.failure : Theme.textPrimary) : Theme.textSecondary)
                .monospacedDigit()
                .padding(.horizontal, 9)
                .frame(height: 22)
                .background(on ? (alert ? Theme.failure.opacity(0.14) : Theme.overlay(0.08)) : .clear, in: .capsule)
                .overlay(Capsule().strokeBorder(on ? .clear : Theme.hairline(0.08)))
                .contentShape(.capsule)
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: Network

    private var shownRequests: [PreviewRequest] {
        switch filter {
        case .all: log.requests
        case .failed: log.requests.filter(\.failed)
        case .fetch: log.requests.filter(\.isFetch)
        }
    }

    private var network: some View {
        let rows = shownRequests
        return list(empty: rows.isEmpty, emptyText: filter == .failed ? "Nothing failed" : "No requests yet",
                    last: rows.last?.id) {
            ForEach(rows) { request in
                requestRow(request)
                    .id(request.id)
                if model.drawerRow == request.id {
                    requestDetail(request)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                }
            }
        }
    }

    private func requestRow(_ request: PreviewRequest) -> some View {
        let failed = request.failed
        let tint = failed ? Theme.failure : Theme.textSecondary
        return Button { toggle(request.id) } label: {
            HStack(spacing: 14) {
                Text(request.status.map { $0 == 0 ? "—" : "\($0)" } ?? "")
                    .frame(width: 30, alignment: .leading)
                    .foregroundStyle(tint)
                Text(request.method)
                    .frame(width: 44, alignment: .leading)
                    .foregroundStyle(tint)
                Text(request.shown(on: model.url))
                    .foregroundStyle(failed ? Theme.failure : Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Text(request.time ?? "")
                    .foregroundStyle(Theme.textTertiary)
            }
            .font(TypeScale.mono(12))
            .monospacedDigit()
            .padding(.horizontal, 14)
            .frame(height: 25)
            .background(failed ? Theme.failure.opacity(model.drawerRow == request.id ? 0.14 : 0.08) : (model.drawerRow == request.id ? Theme.overlay(0.05) : .clear))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(request.url)
        .accessibilityLabel("\(request.method) \(request.shown(on: model.url)), \(request.status.map(String.init) ?? "no status")\(failed ? ", failed" : "")")
        .accessibilityHint(model.drawerRow == request.id ? "Hides the details" : "Shows the details")
    }

    private func requestDetail(_ request: PreviewRequest) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(responseTitle(request))
                    .foregroundStyle(Theme.textSecondary)
                if let response = request.response, !response.isEmpty {
                    Text(response)
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(5)
                        .textSelection(.enabled)
                } else if !request.body.isEmpty {
                    Text("Sent: " + request.body)
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(4)
                        .textSelection(.enabled)
                }
                Text(removedLine(request))
                    .foregroundStyle(Theme.textTertiary)
            }
            .font(TypeScale.mono(11.5))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(Theme.overlay(0.05), in: .rect(cornerRadius: 8))
            HStack(spacing: 8) {
                CTButton("Copy as cURL") { actions.copy { PreviewLogText.curl(request, scrub: $0) } }
                Spacer(minLength: 8)
                if let send = actions.send, let name = actions.agentName {
                    let page = model.url
                    let go = { send { $0(withNote(PreviewLogText.message(request, page: page))) } }
                    noteField(go)
                    CTButton("Send to \(name)", style: .coral, action: go)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    /// "Response 500 · 1.2 s", "No answer · Load failed".
    private func responseTitle(_ request: PreviewRequest) -> String {
        var parts: [String] = []
        if let error = request.error { parts.append("No answer · \(error)") }
        else if let status = request.status, status > 0 { parts.append("Response \(status)") }
        else { parts.append(request.kind.isEmpty ? "Request" : request.kind.capitalized) }
        if let time = request.time { parts.append(time) }
        return parts.joined(separator: " · ")
    }

    /// "Authorization, Cookie: removed before sending": named whether or not the page set them, so the rule shows.
    private func removedLine(_ request: PreviewRequest) -> String {
        let names = request.removed.isEmpty ? ["Authorization", "Cookie"] : request.removed.map { name in
            name.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: "-")
        }
        return names.joined(separator: ", ") + ": removed before sending"
    }

    // MARK: Console

    private var shownLines: [PreviewConsoleLine] {
        switch level {
        case .all: log.lines
        case .errors: log.lines.filter { $0.level == .error }
        case .warnings: log.lines.filter { $0.level == .warn }
        }
    }

    private var console: some View {
        let rows = shownLines
        return list(empty: rows.isEmpty, emptyText: level == .all ? "Nothing in the console" : "None", last: rows.last?.id) {
            ForEach(rows) { line in
                consoleRow(line)
                    .id(line.id)
                if model.drawerRow == line.id {
                    consoleDetail(line)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                }
            }
        }
    }

    private func consoleRow(_ line: PreviewConsoleLine) -> some View {
        let color: Color = line.level == .error ? Theme.failure : line.level == .warn ? Theme.needs : Theme.textPrimary
        return Button { toggle(line.id) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Circle()
                    .fill(line.level == .error ? Theme.failure : line.level == .warn ? Theme.needs : Theme.textTertiary.opacity(0.5))
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
                Text(line.text)
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                if let source = line.source {
                    // "page.tsx:42:7"; an inline script's "/:11:24" whole, not just ":11:24".
                    let file = (source as NSString).lastPathComponent
                    Text(file.hasPrefix(":") ? source : file)
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            .font(TypeScale.mono(12))
            .padding(.horizontal, 14)
            .frame(height: 25)
            .background(line.level == .error ? Theme.failure.opacity(model.drawerRow == line.id ? 0.14 : 0.08) : (model.drawerRow == line.id ? Theme.overlay(0.05) : .clear))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(line.source ?? "")
        .accessibilityLabel("\(line.level == .error ? "Error" : line.level == .warn ? "Warning" : "Log"): \(line.text)")
    }

    private func consoleDetail(_ line: PreviewConsoleLine) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(line.text)
                    .foregroundStyle(Theme.textPrimary)
                    .textSelection(.enabled)
                if let source = line.source {
                    Text("At \(source)").foregroundStyle(Theme.textSecondary)
                }
                if let stack = line.stack, !stack.isEmpty {
                    Text(stack)
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(10)
                        .textSelection(.enabled)
                }
            }
            .font(TypeScale.mono(11.5))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(Theme.overlay(0.05), in: .rect(cornerRadius: 8))
            HStack(spacing: 8) {
                CTButton("Copy") { actions.copy { $0(line.text + (line.stack.map { "\n" + $0 } ?? "")) } }
                Spacer(minLength: 8)
                if let send = actions.send, let name = actions.agentName {
                    let page = model.url
                    let go = { send { $0(withNote(PreviewLogText.message(line, page: page))) } }
                    noteField(go)
                    CTButton("Send to \(name)", style: .coral, action: go)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    // MARK: Shared

    private func toggle(_ id: Int) {
        withAnimation(reduceMotion ? nil : Motion.standard) { model.drawerRow = model.drawerRow == id ? nil : id }
    }

    /// The rows, following the newest unless one is open.
    private func list<Rows: View>(empty: Bool, emptyText: String, last: Int?, @ViewBuilder rows: () -> Rows) -> some View {
        let rows = rows()
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    rows
                }
                .padding(.vertical, 4)
            }
            .overlay {
                if empty {
                    Text(emptyText)
                        .font(TypeScale.caption)
                        .foregroundStyle(Theme.textTertiary)
                        .transition(.opacity)
                }
            }
            .onChange(of: last) { _, last in
                guard model.drawerRow == nil, let last else { return }
                proxy.scrollTo(last, anchor: .bottom)
            }
        }
    }
}
