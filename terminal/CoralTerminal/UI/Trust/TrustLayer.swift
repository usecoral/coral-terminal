import SwiftUI

// The trust layer (docs/36 §11): the one module that dims the window or a page and presents window-level modals
// (sheets, alerts, panels). Trust surfaces (the close sheet, paste confirmation, Secure Input, the permission and
// secret sheets' dim) live here; everything else asks here, the engine included (paste, Secure Input).
// `TrustLayerTests` fails when a file outside `UI/Trust` presents a sheet or draws a dim of its own, or uses one of
// these entry points without being on its list, so a lookalike drawn anywhere else never comes with the dim.

/// The dim under a trust card: black at `opacity`, taking the clicks under it (`tap`, nothing by default) and
/// hidden from VoiceOver. It fades in and out.
struct TrustScrim: View {
    let opacity: Double
    var tap: () -> Void = {}

    var body: some View {
        Theme.scrim.opacity(opacity)
            .contentShape(.rect)
            .onTapGesture(perform: tap)
            .transition(.opacity)
            .accessibilityHidden(true)
    }
}

/// A slot's own dim, under something that slot shows (the ⌘N composer, All code). It covers only the frame it is
/// given, never the bar or the sidebar, so it can't pass for a trust dim.
struct SlotDim: View {
    let opacity: Double
    var cornerRadius: CGFloat = 0
    let tap: () -> Void

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(Theme.scrim.opacity(opacity))
            .contentShape(.rect)
            .onTapGesture(perform: tap)
            .accessibilityHidden(true)
    }
}

/// A sheet over a page (permission and secret sheets, Terminal settings): the page dims, and the card fades in
/// and drops a little, like a macOS sheet (opacity only with Reduce Motion). Its two layers land in the page's
/// ZStack.
struct TrustPageSheet<Item, Card: View>: View {
    let item: Item?
    let top: CGFloat
    @ViewBuilder let card: (Item) -> Card

    static var dim: Double { 0.28 }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let item {
            TrustScrim(opacity: Self.dim)
                .ignoresSafeArea()
            card(item)
                .padding(.top, top)
                .padding(.horizontal, 24)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -12)))
                .zIndex(1)
        }
    }
}

extension View {
    /// A window-level SwiftUI sheet, presented by the trust layer.
    func trustSheet<Item: Identifiable, Content: View>(
        item: Binding<Item?>, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping (Item) -> Content
    ) -> some View {
        sheet(item: item, onDismiss: onDismiss, content: content)
    }
}
