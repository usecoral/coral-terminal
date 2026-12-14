#if MISSIONS
import SwiftUI

/// Coral's mark at 20pt, as the card's header draws it (Figma M1): a dark tile, a gloss, eight dots in a ring.
struct CoralMarkSmall: View {
    private static let dots: [(CGFloat, CGFloat, Double)] = [
        (9.02, 4.63, 1), (12.12, 5.92, 1), (5.92, 5.92, 1),
        (13.41, 9.02, 0.45), (12.12, 12.12, 0.45), (9.02, 13.41, 0.45), (5.92, 12.12, 0.45), (4.63, 9.02, 0.45),
    ]

    var body: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(colors: [Color(white: 0.17), .black], startPoint: .top, endPoint: .bottom)
            LinearGradient(colors: [.white.opacity(0.16), .white.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: 10)
            ForEach(Self.dots.indices, id: \.self) { i in
                Circle()
                    .fill(.white.opacity(Self.dots[i].2))
                    .frame(width: 1.96, height: 1.96)
                    .offset(x: Self.dots[i].0, y: Self.dots[i].1)
            }
        }
        .frame(width: 20, height: 20)
        .clipShape(.rect(cornerRadius: 4.49, style: .continuous))
        .shadow(color: .black.opacity(0.25), radius: 0.47, y: 0.2)
        .accessibilityHidden(true)
    }
}
#endif
