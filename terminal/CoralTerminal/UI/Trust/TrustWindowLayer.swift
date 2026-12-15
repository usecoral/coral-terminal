import SwiftUI

/// The window's top trust layer, above every column and overlay: S6 (closing a tab whose start made a worktree),
/// turning the agent hooks on (T3.5), a crash report's ask (T8.3), Restore agents? (T4.2), a layout from someone else (L9), a
/// mod's consent card (P2.5), Share… (P8.2) and Bring in from herdr (P8.8) and a view's action that asks first (docs/39 section 3.3), over the whole window on a 35% dim (a click on it cancels). The card comes down from the top of the
/// canvas, centered on the canvas and the inspector together; a fade with Reduce Motion.
struct TrustWindowLayer: View {
    let starter: TabStarter
    let ui: WorkspaceUI
    /// The canvas and the inspector together, in the window's coordinates.
    let covered: CGRect
    let size: CGSize

    static let dim = 0.35
    private var consent: ModConsent { .shared }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .top) {
            if let ask = starter.closing {
                TrustScrim(opacity: Self.dim) { starter.cancelClose() }
                CloseWorktreeSheet(ask: ask, ui: ui, cancel: { starter.cancelClose() },
                                   remove: { starter.closeRemovingWorktree() },
                                   keep: { starter.closeKeepingWorktree() })
                    .padding(.top, TopBar.height + 56)
                    .padding(.leading, covered.minX)
                    .padding(.trailing, max(size.width - covered.maxX - WorkspaceView.gap, 0))
                    .padding(.horizontal, 24)
                    .frame(maxWidth: .infinity, alignment: .top)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -8)))
                    .id(ask.tab)
                    .zIndex(1)
            } else if let ask = starter.worktreeAsk {
                TrustScrim(opacity: Self.dim) { starter.answerWorktreeAsk(ask.id, yes: false) }
                WorktreeAskSheet(ask: ask, ui: ui) { starter.answerWorktreeAsk(ask.id, yes: $0) }
                    .padding(.top, TopBar.height + 56)
                    .padding(.leading, covered.minX)
                    .padding(.trailing, max(size.width - covered.maxX - WorkspaceView.gap, 0))
                    .padding(.horizontal, 24)
                    .frame(maxWidth: .infinity, alignment: .top)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -8)))
                    .id(ask.id)
                    .zIndex(1)
            } else if let tab = ui.hooksAsk {
                TrustScrim(opacity: Self.dim) { ui.closeHooksSheet() }
                AgentHooksSheet(ui: ui, notNow: { ui.closeHooksSheet() }, turnOn: { ui.turnOnAgentHooks() })
                    .padding(.top, TopBar.height + 56)
                    .padding(.leading, covered.minX)
                    .padding(.trailing, max(size.width - covered.maxX - WorkspaceView.gap, 0))
                    .padding(.horizontal, 24)
                    .frame(maxWidth: .infinity, alignment: .top)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -8)))
                    .id("hooks-" + tab)
                    .zIndex(1)
            } else if let crash = ui.crashAsk {
                // A click outside doesn't answer it: the report only goes or stays on a button.
                TrustScrim(opacity: Self.dim) {}
                CrashReportSheet(model: crash, ui: ui)
                    .padding(.top, TopBar.height + 56)
                    .padding(.leading, covered.minX)
                    .padding(.trailing, max(size.width - covered.maxX - WorkspaceView.gap, 0))
                    .padding(.horizontal, 24)
                    .frame(maxWidth: .infinity, alignment: .top)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -8)))
                    .id(crash.id)
                    .zIndex(1)
            } else if let restore = ui.restoreAgents {
                // Restore agents? (T4.2): a click outside answers nothing; it goes only on Restore or Not now.
                TrustScrim(opacity: Self.dim) {}
                RestoreSheet(restore: restore, room: CGSize(width: size.width - 48, height: size.height - 48))
                    .padding(.top, max(min((size.height - 600) / 2, TopBar.height + 56), 24))
                    .padding(.horizontal, 24)
                    .frame(maxWidth: .infinity, alignment: .top)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -8)))
                    .id("restore")
                    .zIndex(1)
            } else if let ask = ui.layoutAsk {
                // A layout from someone else, asked about once (L9, Figma Z3): Coral's own card, centered on the
                // window. It rises 8 pt as it comes in.
                TrustScrim(opacity: Self.dim) { ui.answerLayoutAsk(use: false) }
                // The card never runs past the window: on a short one it starts higher and its middle scrolls.
                let top = max(min(TopBar.height + 120, size.height * 0.12), 24)
                LayoutAskSheet(ui: ui, ask: ask, maxHeight: max(size.height - top - 24, 240))
                    .padding(.top, top)
                    .padding(.horizontal, 24)
                    .frame(maxWidth: .infinity, alignment: .top)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
                    .id("layout-" + ask.entry.id)
                    .zIndex(1)
            } else if let ask = consent.asking(in: ObjectIdentifier(ui)) {
                // A mod's powers, asked about before they are used in this project (P2.5, Figma B2): a click outside
                // answers nothing; it goes only on Allow or Don't allow (Esc). The mod draws behind the dim.
                TrustScrim(opacity: Self.dim) {}
                ModConsentCard(ask: ask, consent: consent)
                    .padding(.top, TopBar.height + 96)
                    .padding(.horizontal, 24)
                    .frame(maxWidth: .infinity, alignment: .top)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
                    .id("consent-" + ask.id.uuidString)
                    .zIndex(1)
            } else if let ask = ui.cloneAsk {
                // Add project (T2.11, Figma K4): a click outside cancels, as Esc does.
                TrustScrim(opacity: Self.dim) { ask.cancel() }
                CloneSheet(ask: ask)
                    .padding(.top, TopBar.height + 56)
                    .padding(.leading, covered.minX)
                    .padding(.trailing, max(size.width - covered.maxX - WorkspaceView.gap, 0))
                    .padding(.horizontal, 24)
                    .frame(maxWidth: .infinity, alignment: .top)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -8)))
                    .id("clone")
                    .zIndex(1)
            } else if let ask = ui.feedbackAsk {
                // Send Feedback (K3+++, Figma FB2): a click outside keeps what was typed; Cancel or Esc closes it.
                TrustScrim(opacity: Self.dim) {}
                FeedbackSheet(ask: ask)
                    .padding(.top, TopBar.height + 56)
                    .padding(.leading, covered.minX)
                    .padding(.trailing, max(size.width - covered.maxX - WorkspaceView.gap, 0))
                    .padding(.horizontal, 24)
                    .frame(maxWidth: .infinity, alignment: .top)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -12)))
                    .id("feedback-" + ask.id.uuidString)
                    .zIndex(1)
            } else if let ask = ui.shareAsk {
                // Share… (P8.2, Figma D16.1): a click outside answers nothing; Not now (Esc) or Share. Nothing goes
                // public but on Share, once the card has armed.
                TrustScrim(opacity: Self.dim) {}
                ShareSheet(ask: ask)
                    .padding(.top, TopBar.height + 96)
                    .padding(.horizontal, 24)
                    .frame(maxWidth: .infinity, alignment: .top)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
                    .id("share-" + ask.id.uuidString)
                    .zIndex(1)
            } else if let ask = ui.galleryAsk {
                // Install from the gallery (P8.4, Figma D16.8): a click outside answers nothing; Not now (Esc) or
                // Install, once the card has armed. Nothing is installed but on Install.
                TrustScrim(opacity: Self.dim) {}
                GallerySheet(ask: ask)
                    .padding(.top, TopBar.height + 96)
                    .padding(.horizontal, 24)
                    .frame(maxWidth: .infinity, alignment: .top)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
                    .id("gallery-" + ask.id.uuidString)
                    .zIndex(1)
            } else if let ask = ui.herdrAsk {
                // Bring in from herdr (P8.8, Figma D17): a click outside answers nothing; Esc is Cancel or Not now.
                // It rises 8 pt and fades in, 180 ms; a fade with Reduce Motion.
                TrustScrim(opacity: Self.dim) {}
                HerdrSheet(ask: ask)
                    .padding(.top, TopBar.height + 96)
                    // D18.1's card may be as tall as the window: its boxes scroll before it touches the edge.
                    .padding(.bottom, 24)
                    .padding(.horizontal, 24)
                    .frame(maxWidth: .infinity, alignment: .top)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
                    .id("herdr-" + ask.id.uuidString)
                    .zIndex(1)
            } else if let ask = AgentStartAsks.shared.asking(in: AnyHashable(ObjectIdentifier(ui))) {
                // An agent asks to start agents in a project (AS4, docs/41 §2.5): Coral's own card. A click outside
                // answers nothing; Don't allow or Esc does, and Allow or Only this one once the card has armed.
                TrustScrim(opacity: Self.dim) {}
                AgentStartCard(ask: ask, asks: .shared)
                    .padding(.top, TopBar.height + 96)
                    .padding(.horizontal, 24)
                    .frame(maxWidth: .infinity, alignment: .top)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
                    .id("agent-start-" + ask.id.uuidString)
                    .zIndex(1)
            } else if let ask = ModActionAsks.shared.asking(in: AnyHashable(ObjectIdentifier(ui))) {
                // A view's action that asks first (docs/39 section 3.3, Figma K3.1): Coral's own card naming the mod.
                // A click outside answers nothing; Cancel or Esc does, and the verb once the card has armed.
                TrustScrim(opacity: Self.dim) {}
                ModActionConfirm(ask: ask, asks: .shared)
                    .padding(.top, TopBar.height + 96)
                    .padding(.horizontal, 24)
                    .frame(maxWidth: .infinity, alignment: .top)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
                    .id("action-" + ask.id.uuidString)
                    .zIndex(1)
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.2) : Motion.standard, value: ui.layoutAsk?.entry)
        .animation(reduceMotion ? .easeOut(duration: 0.2) : Motion.standard, value: starter.closing?.tab)
        .animation(reduceMotion ? .easeOut(duration: 0.2) : Motion.standard, value: starter.worktreeAsk?.id)
        .animation(reduceMotion ? .easeOut(duration: 0.2) : Motion.standard, value: ui.hooksAsk)
        .animation(reduceMotion ? .easeOut(duration: 0.2) : Motion.standard, value: ui.crashAsk?.id)
        .animation(reduceMotion ? .easeOut(duration: 0.2) : Motion.standard, value: ui.restoreAgents == nil)
        .animation(reduceMotion ? .easeOut(duration: 0.18) : Motion.standard, value: ui.cloneAsk == nil)
        .animation(reduceMotion ? .easeOut(duration: 0.18) : .easeOut(duration: 0.2), value: ui.feedbackAsk == nil)
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.32, bounce: 0.18), value: ui.shareAsk?.id)
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.32, bounce: 0.18), value: ui.galleryAsk?.id)
        .animation(.easeOut(duration: reduceMotion ? 0.15 : 0.18), value: ui.herdrAsk?.id)
        // Figma B2: the card rises 8 pt on a spring as the dim fades in; a 0.15 s fade with Reduce Motion.
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.32, bounce: 0.18),
                   value: consent.asking(in: ObjectIdentifier(ui))?.id)
        // AS4: the same rise as the consent card.
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.32, bounce: 0.18),
                   value: AgentStartAsks.shared.asking(in: AnyHashable(ObjectIdentifier(ui)))?.id)
        // Figma K3.1: the same rise as the consent card.
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.32, bounce: 0.18),
                   value: ModActionAsks.shared.asking(in: AnyHashable(ObjectIdentifier(ui)))?.id)
    }
}
