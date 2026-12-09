import SwiftUI

/// The top of the terminal's card for a pasted image (T5.7): "Image #1 · 1170 × 2532 · pasted 9:38" over the
/// picture, whole, inside a box with a faint backdrop. The card around it and its rows (Quick Look, Reveal in
/// Finder, Copy image) are the link card's own (`LinkCard`).
struct ImageCardHead: View {
    let image: PastedImage

    @State private var bitmap: CGImage?
    @Environment(\.displayScale) private var scale

    /// The box the picture is fitted in.
    static let box = CGSize(width: 236, height: 202)
    /// The backdrop left around the picture.
    static let inset: CGFloat = 8
    /// The head and the three rows under it, for placing the card above a placeholder low in the pane.
    static let cardHeight: CGFloat = 330

    private var room: CGSize {
        CGSize(width: Self.box.width - 2 * Self.inset, height: Self.box.height - 2 * Self.inset)
    }

    var body: some View {
        let pixels = ImageBitmaps.pixels(for: image.pixelSize, in: room, scale: scale, fill: false)
        VStack(alignment: .leading, spacing: 2) {
            Text(ImageWords.header(image))
                .font(TypeScale.small)
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Theme.overlay(0.05))
                if let bitmap {
                    Image(decorative: bitmap, scale: scale)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(.rect(cornerRadius: 4))
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.hairline(0.08), lineWidth: 1))
                        .frame(width: room.width, height: room.height)
                        .transition(.opacity)
                }
            }
            .frame(width: Self.box.width, height: Self.box.height)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 2)
            .accessibilityHidden(true)
        }
        .task(id: ImageBitmaps.Ask(file: image.file, pixels: pixels)) {
            await ImageBitmaps.show(image.file, pixels: pixels, in: $bitmap)
        }
    }
}
