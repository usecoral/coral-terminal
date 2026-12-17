import AppKit
import CoralCrash
import SwiftUI

/// Help › Send Feedback… while its sheet shows (K3+++, Figma FB2): what the person typed, whether the versions line
/// goes with it, an email for a reply. Nothing leaves the Mac until Send, and then only what the sheet shows.
@MainActor
@Observable
final class FeedbackAsk {
    /// Made once, so pressing Send again after a failure is the same note, never a second one.
    let id = UUID()
    var text = ""
    var includeVersions = true
    var email = ""
    var sending = false
    /// Why it didn't go, under the buttons; the text stays.
    var problem: String?
    /// The one line sent with it, shown as it is sent.
    let versions: String

    @ObservationIgnored var send: () -> Void = {}
    @ObservationIgnored var cancel: () -> Void = {}
    @ObservationIgnored var mail: () -> Void = {}

    init(versions: String) { self.versions = versions }

    var canSend: Bool { !sending && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// The note as the sender takes it.
    var note: Feedback {
        Feedback(id: id, app: .terminal, text: text, versions: includeVersions ? versions : nil,
                 email: email.isEmpty ? nil : email)
    }

    /// "Coral Terminal 0.1.7 (11) · macOS 26.1 (25B78) · Mac15,6": the same facts a crash report starts with.
    static func versionsLine(_ machine: CrashMachine = .current) -> String {
        "Coral Terminal \(machine.version) (\(machine.build)) · \(machine.os) · \(machine.model)"
    }

    /// The mail fallback (Figma FB3): to hello@usecoral.app, with the text and the versions line, for the person's
    /// own mail app to send or not.
    var mailURL: URL? {
        var parts = URLComponents()
        parts.scheme = "mailto"
        parts.path = FeedbackAsk.address
        var body = text
        if includeVersions { body += "\n\n-\n" + versions }
        parts.queryItems = [URLQueryItem(name: "subject", value: "Coral Terminal feedback"),
                            URLQueryItem(name: "body", value: body)]
        return parts.url
    }

    static let address = "hello@usecoral.app"

    /// What a failure says.
    static func words(for error: Error) -> String {
        switch error as? FeedbackSender.Failure {
        case .invalid(.textTooLong): "That's more than \(Feedback.maxText) characters. Shorten it a little."
        case .invalid(.invalidEmail): "That email doesn't look right."
        case .invalid(.invalidHandle): "That X handle doesn't look right."
        case .invalid: "Couldn't send that. Check the text."
        case .rateLimited: "Too many at once. Try again in a minute, or email us."
        default: "Couldn't send. Try again, or email us."
        }
    }
}

/// The sheet (Figma FB2): one text box, the exact line sent, an optional email, Send.
struct FeedbackSheet: View {
    @Bindable var ask: FeedbackAsk
    @FocusState private var focus: Field?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Field { case text, email }

    static let title = "Send Feedback"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(Self.title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .accessibilityAddTraits(.isHeader)
            ZStack(alignment: .topLeading) {
                if ask.text.isEmpty {
                    Text("What happened, or what would make Coral better?")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.horizontal, 5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                TextEditor(text: $ask.text)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textPrimary)
                    .scrollContentBackground(.hidden)
                    .focused($focus, equals: .text)
                    .accessibilityLabel("What happened")
            }
            .padding(8)
            .frame(height: 140)
            .background(Theme.overlay(0.06), in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(focus == .text ? Theme.coral.opacity(0.7) : Theme.hairline(0.1), lineWidth: 1))
            Toggle(isOn: $ask.includeVersions) {
                Text("Include \(ask.versions)")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.checkbox)
            TextField("Email, if you want a reply", text: $ask.email)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(Theme.textPrimary)
                .focused($focus, equals: .email)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Theme.overlay(0.06), in: .rect(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(focus == .email ? Theme.coral.opacity(0.7) : Theme.hairline(0.1), lineWidth: 1))
                .accessibilityLabel("Email for a reply, optional")
            if let problem = ask.problem {
                HStack(spacing: 6) {
                    Text(problem)
                        .font(TypeScale.small)
                        .foregroundStyle(Theme.failure)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Email us") { ask.mail() }
                        .buttonStyle(.plain)
                        .font(TypeScale.small)
                        .foregroundStyle(Theme.coral)
                        .accessibilityLabel("Email \(FeedbackAsk.address) instead")
                }
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -4)))
            }
            HStack(spacing: 8) {
                Text("Only what's on this sheet is sent.")
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                SheetChoiceButton(title: "Cancel", key: "esc", style: .plain, focused: false) { ask.cancel() }
                SheetChoiceButton(title: ask.sending ? "Sending…" : "Send", key: "⌘↵", style: .coral, focused: false) {
                    if ask.canSend { ask.send() }
                }
                .opacity(ask.canSend ? 1 : 0.5)
                .disabled(!ask.canSend)
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 20)
        .frame(width: 480, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 14).fill(Theme.card)
                .shadow(color: Theme.popoverShadow, radius: 18, y: 6)
        }
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.popoverHairline, lineWidth: 1))
        .animation(reduceMotion ? .easeOut(duration: 0.15) : Motion.standard, value: ask.problem)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel(Self.title)
        .onAppear { focus = .text }
    }
}
