import CoralCrash
import SwiftUI

/// One crash being asked about (T8.3, `CrashAsk`): the report as it would be sent, and where sending is.
@MainActor @Observable
final class CrashAskModel: Identifiable {
    enum Phase: Equatable {
        case asking
        case sending
        case sent
        case failed(String)
    }

    enum Choice: Int, CaseIterable, Sendable {
        case details, dontSend, send
    }

    let report: CrashReport
    /// Nil when this build has no relay: Send is off and the sheet says so.
    let sender: CrashReportSender?
    var phase: Phase = .asking
    var expanded = false
    /// The button with the keyboard ring; ↵ presses it. Send when it opens.
    var focus: Choice = .send
    /// Closes the sheet (the window sets it).
    @ObservationIgnored var onFinish: () -> Void = {}
    /// When the sheet showed: ↵ and Space do nothing for `keyGrace`, so a key already on its way to a tab can't
    /// answer it.
    @ObservationIgnored var shownAt = Date()
    static let keyGrace: TimeInterval = 0.6

    nonisolated var id: UUID { report.id }

    init(report: CrashReport, sender: CrashReportSender?) {
        self.report = report
        self.sender = sender
    }

    var canSend: Bool { sender != nil && phase != .sending && phase != .sent }

    func toggle() {
        withAnimation(Motion.standard) { expanded.toggle() }
    }

    func moveFocus(_ step: Int) {
        let all = Choice.allCases
        withAnimation(Motion.hover) { focus = all[(focus.rawValue + step + all.count) % all.count] }
    }

    /// ↵ or Space from the window's keys; a click calls the action itself.
    func press(now: Date = Date()) {
        guard now.timeIntervalSince(shownAt) >= Self.keyGrace else { return }
        switch focus {
        case .details: toggle()
        case .dontSend: dontSend()
        case .send: send()
        }
    }

    func dontSend() {
        guard phase != .sending, phase != .sent else { return }
        onFinish()
    }

    func send() {
        guard let sender, canSend else { return }
        withAnimation(Motion.standard) { phase = .sending }
        let report = self.report
        Task { @MainActor in
            do {
                try await sender.send(report)
                withAnimation(Motion.standard) { phase = .sent }
                try? await Task.sleep(for: .seconds(1.2))
                onFinish()
            } catch {
                withAnimation(Motion.standard) { phase = .failed(Self.message(for: error)) }
            }
        }
    }

    static func message(for error: Error) -> String {
        switch error as? CrashReportSender.Failure {
        case .rateLimited: "Too many reports right now. Try again later."
        case .network: "Couldn\u{2019}t reach Coral\u{2019}s server. Try again later."
        default: "Couldn\u{2019}t send it. Try again later."
        }
    }
}

/// "Coral Terminal quit unexpectedly" (Figma "Crash reports · T8.3", A): what happened in one line, what the report
/// holds and never holds, "Show what's sent" with the exact text, then Don't send or Send (the default). The window's
/// keys drive it like the other trust sheets: ↵ or Space presses the ringed control, Esc is Don't send, Tab and ⇧Tab
/// move the ring through "Show what's sent", Don't send and Send (`WorkspaceWindowController`).
struct CrashReportSheet: View {
    @Bindable var model: CrashAskModel
    let ui: WorkspaceUI

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let appTitle = "Coral Terminal quit unexpectedly"
    static let partTitle = "A part of Coral Terminal quit unexpectedly"
    static let facts: [(label: String, value: String)] = [
        ("Sends", "Version, Mac model, macOS, and where in the code it crashed"),
        ("Never", "Names, files, folders, or anything you or your agents typed"),
        ("Goes to", "Coral\u{2019}s own server. Deleted after 90 days."),
    ]
    static let after = "Stop asking in Settings \u{203A} Privacy."
    static let notSetUp = "Sending isn\u{2019}t set up in this copy of Coral Terminal."

    static func title(_ report: CrashReport) -> String {
        report.process == nil ? appTitle : partTitle
    }

    /// What the person saw, then the summary: "A memory error in Session.read. Send the report so it gets fixed."
    static func line(_ report: CrashReport) -> String {
        let part: String? = switch report.process {
        case "coral-pty-host": "The helper that keeps your tabs running crashed."
        case "coral-hook": "The helper that tells Coral Terminal what your agents are doing crashed."
        case "coral-terminal": "The coral-terminal command crashed."
        default: nil
        }
        return [part, report.summary, "Send the report so it gets fixed."].compactMap { $0 }.joined(separator: " ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(Self.title(model.report))
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(Self.line(model.report))
                .font(TypeScale.body)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 7) {
                ForEach(Self.facts, id: \.label) { fact in
                    GridRow {
                        Text(fact.label)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.textTertiary)
                            .frame(width: 80, alignment: .leading)
                        Text(fact.value)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.overlay(0.035), in: .rect(cornerRadius: 9))
            .padding(.top, 4)
            disclosure
            if model.expanded {
                reportText
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -4)))
            }
            Text(Self.after)
                .font(.system(size: 12))
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                status
                Spacer(minLength: 8)
                SheetChoiceButton(title: "Don\u{2019}t send", key: "esc", style: .plain,
                                  focused: model.focus == .dontSend, action: model.dontSend)
                    .disabled(model.phase == .sending || model.phase == .sent)
                    .opacity(model.phase == .sending || model.phase == .sent ? 0.5 : 1)
                SheetChoiceButton(title: sendTitle, key: "↵", style: .coral,
                                  focused: model.focus == .send, action: model.send)
                    .disabled(!model.canSend)
                    .opacity(model.canSend ? 1 : 0.5)
            }
            .padding(.top, 10)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 20)
        .frame(width: 460, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 14).fill(Theme.card)
                .shadow(color: Theme.popoverShadow, radius: 18, y: 6)
        }
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.popoverHairline, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel(Self.title(model.report))
        .onAppear {
            model.focus = .send
            ui.announce("\(Self.title(model.report)) \(Self.line(model.report))")
        }
        .onChange(of: model.phase) { _, phase in
            if phase == .sent { ui.announce("Sent. Thank you.") }
            if case .failed(let why) = phase { ui.announce(why) }
        }
    }

    private var disclosure: some View {
        Button(action: model.toggle) {
            HStack(spacing: 5) {
                Icon(.arrowRight, size: 11, lineWidth: 2)
                    .rotationEffect(.degrees(model.expanded ? 90 : 0))
                Text(model.expanded ? "Hide what\u{2019}s sent" : "Show what\u{2019}s sent")
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(Theme.coral)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
            // The keyboard ring, as on the sheet's buttons.
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Theme.coral.opacity(model.focus == .details ? 1 : 0), lineWidth: 2)
            }
        }
        .padding(.leading, -4)
        .buttonStyle(.plain)
        .accessibilityLabel("What\u{2019}s sent")
        .accessibilityValue(model.expanded ? "Shown" : "Hidden")
        .accessibilityHint("Shows the exact text of the report")
    }

    /// The report exactly as sent. Lines don't wrap: a stack frame per line reads better scrolled sideways.
    private var reportText: some View {
        ScrollView([.vertical, .horizontal]) {
            Text(model.report.text)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Theme.textPrimary)
                .textSelection(.enabled)
                .fixedSize()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
        }
        .frame(height: 220)
        .background(Theme.overlay(0.035), in: .rect(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.hairline(0.1), lineWidth: 1))
        .accessibilityLabel("Report text")
    }

    private var sendTitle: String {
        switch model.phase {
        case .sending: "Sending\u{2026}"
        case .failed: "Try again"
        default: "Send"
        }
    }

    @ViewBuilder private var status: some View {
        Group {
            switch model.phase {
            case .asking where model.sender == nil:
                Text(Self.notSetUp).foregroundStyle(Theme.textTertiary)
            case .sent:
                HStack(spacing: 4) {
                    Icon(.tick, size: 12, lineWidth: 2)
                    Text("Sent. Thank you.")
                }
                .foregroundStyle(Theme.done)
            case .failed(let message):
                Text(message).foregroundStyle(Theme.failure)
            default:
                EmptyView()
            }
        }
        .font(.system(size: 11.5))
        .fixedSize(horizontal: false, vertical: true)
        .transition(.opacity)
    }
}
