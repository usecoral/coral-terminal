import SwiftUI

/// `coral/small-button`: "Stop". A small bordered button that sits in a row, as `SmallButton` draws it. Taken from
/// the Servers menu's row (Open, Stop, Start).
struct SmallButtonBlock: View {
    let title: String
    /// What it does, said on hover.
    var tip: String? = nil
    let action: () -> Void

    var body: some View {
        SmallButton(title: title, action: action)
            .tip(tip ?? "")
    }
}
