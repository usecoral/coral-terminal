#if CORAL_MEMORY
import AppKit
import SwiftUI

/// Trust-layer consent card for Coral Memory (`MEM4.1`).
/// Arms after `0.8 s` (`CardArm`) in the key Settings window, never confirms on Return, Space, or held repeats, and names:
/// 1. Local storage on this Mac (`~/Library/Application Support/Coral/Memory`).
/// 2. Background distillation via `claude -p` on the user's Claude Code login.
/// 3. Per-agent vendor sharing for every agent the user picks.
struct MemoryConsentCard: View {
    @Bindable var model: MemoryPageModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let title = "Turn on Coral Memory?"
    static let subtitle = "Coral keeps durable work notes and project decisions across coding sessions. Nothing is sent to Coral's servers."

    var body: some View {
        let armed = model.consentArm.armedShown
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(Self.title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(Self.subtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            MemoryCappedHeight(height: 350) {
                ViewThatFits(in: .vertical) {
                    scrollableBody
                    ScrollView {
                        scrollableBody
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
            }

            if let error = model.consentError {
                Text(error)
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.failure)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Text("Turn off or delete everything any time in Settings \u{203A} Memory.")
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                SheetChoiceButton(title: "Not now", key: "esc", style: .plain, focused: false) {
                    model.cancelConsent()
                }
                SheetChoiceButton(title: "Turn on", key: "\u{2318}\u{21A9}", style: .coral, focused: false) {
                    Task { await model.confirmConsent(by: .click) }
                }
                .disabled(model.consentAgents.isEmpty)
                .opacity(armed && !model.consentAgents.isEmpty ? 1 : 0.45)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: armed)
                .accessibilityHint(armed ? "" : "Waits a moment before it can be pressed")
                .accessibilityAction(.default) {
                    Task { await model.confirmConsent(by: .accessibility) }
                }
            }
        }
        .padding(20)
        .frame(width: 540, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 14).fill(Theme.card)
                .shadow(color: Theme.popoverShadow, radius: 18, y: 6)
        }
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.popoverHairline, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel(Self.title)
        .onAppear {
            let isKey = SettingsWindowController.shared.settingsWindow?.isKeyWindow == true
            model.consentArm.inKeyWindow = isKey
            model.consentArm.shown = true
        }
        .onDisappear {
            model.consentArm.shown = false
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard (note.object as? NSWindow) === SettingsWindowController.shared.settingsWindow else { return }
            model.consentArm.inKeyWindow = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            guard (note.object as? NSWindow) === SettingsWindowController.shared.settingsWindow else { return }
            model.consentArm.inKeyWindow = false
        }
    }

    private var scrollableBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            factsBox
            agentsPickerBox
        }
    }

    private var factsBox: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 8) {
            factRow(
                label: "Stored in",
                value: "\(model.shownRootPath) (owner-only 0700 markdown and SQLite on this Mac). Secrets and personal details are scrubbed."
            )
            factRow(
                label: "Learning",
                value: "Runs claude -p (Haiku, low effort, tools off, up to 40 runs a day) using your own Claude Code login."
            )
            factRow(
                label: "Vendors",
                value: vendorSummary
            )
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.overlay(0.035), in: .rect(cornerRadius: 9))
    }

    private func factRow(label: String, value: String) -> some View {
        GridRow {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textTertiary)
                .frame(width: 72, alignment: .leading)
            Text(value)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var vendorSummary: String {
        let picked = MemoryExtension.offeredAgents.filter { model.consentAgents.contains($0) }
        guard !picked.isEmpty else { return "Pick at least one agent below." }
        let pairs = picked.map { "\($0.displayName) (\(MemoryVendorInfo.vendorName(for: $0)))" }
        return "Injected notes and search answers go to: " + pairs.joined(separator: ", ") + "."
    }

    private var agentsPickerBox: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("AGENTS USING MEMORY")
                .font(TypeScale.section)
                .tracking(0.4)
                .foregroundStyle(Theme.textSecondary)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(Array(MemoryExtension.offeredAgents.enumerated()), id: \.element) { idx, kind in
                    if idx > 0 { SettingsDivider() }
                    let picked = model.consentAgents.contains(kind)
                    HStack(spacing: 10) {
                        AgentIcon(kind: kind, size: 20)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(kind.displayName)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(Theme.textPrimary)
                            Text(MemoryVendorInfo.sharingLine(for: kind))
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.textTertiary)
                        }
                        Spacer(minLength: 8)
                        Toggle("", isOn: Binding(
                            get: { picked },
                            set: { _ in model.toggleConsentAgent(kind) }
                        ))
                        .toggleStyle(.switch)
                        .tint(Theme.coral)
                        .labelsHidden()
                        .controlSize(.small)
                        .accessibilityLabel("\(kind.displayName), \(MemoryVendorInfo.sharingLine(for: kind))")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                }
            }
            .background(Theme.overlay(0.035), in: .rect(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.hairline(0.06), lineWidth: 1))
        }
    }
}

/// Offers its content at most `height` and takes only what the content uses, so a short list keeps a compact card.
struct MemoryCappedHeight: Layout {
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let offered = min(proposal.height ?? height, height)
        return subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: offered)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}
#endif
