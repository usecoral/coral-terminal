import SwiftUI

/// `coral/header`: a panel's title on the left and, when it has one, its count as an amber pill on the right
/// ("Needs you  2"), or the panel's own control there (the Servers menu's filter). Taken from the top bar dropdowns'
/// header, which every dropdown now draws with.
struct HeaderBlock<Trailing: View>: View {
    let title: String
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 28)
        .padding(.bottom, 4)
    }
}

extension HeaderBlock where Trailing == AnyView {
    /// The plain-values form a tree draws: the count, when there is one, as the amber needs pill.
    init(title: String, count: Int? = nil) {
        self.init(title: title) {
            AnyView(Group {
                if let count { NeedsPill(count: count).transition(.opacity) }
            })
        }
    }
}
