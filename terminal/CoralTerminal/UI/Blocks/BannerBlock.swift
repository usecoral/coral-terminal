import SwiftUI

/// `coral/banner`: a wash in `tint` with its dot, a title over one line, and the answers on the right; read as "title.
/// line". Given `focus`, it can be reached by Tab and draws a coral edge while focused, without taking the keyboard on
/// its own. Taken from the start banner (S5).
///
/// Never for a trust surface: an ask, a consent or anything that ends agents is drawn in `UI/Trust` by its own code,
/// so no block change reaches it and nothing built from blocks can pass for it (`BlockCatalogTests`). The Login Items
/// card (T0.13) keeps the same look that way.
struct BannerBlock<Buttons: View>: View {
    let tint: Color
    let title: String
    let line: String
    var focus: FocusState<Bool>.Binding? = nil
    @ViewBuilder let buttons: Buttons

    var body: some View {
        if let focus {
            banner(focused: focus.wrappedValue)
                .focusable()
                .focusEffectDisabled()
                .focused(focus)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("\(title). \(line)")
        } else {
            banner(focused: false)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("\(title). \(line)")
        }
    }

    private func banner(focused: Bool) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Circle()
                .fill(tint)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text(line)
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 12)
            buttons
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.vertical, 10)
        .background(tint.opacity(0.08), in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10)
            .strokeBorder(focused ? Theme.coral : tint.opacity(0.22), lineWidth: focused ? 1.5 : 1))
        .animation(Motion.hover, value: focused)
    }
}
