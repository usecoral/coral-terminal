import SwiftUI

/// The short note floating at the bottom of the canvas (screen 2), with an optional action pill ("Move ⌘M").
struct ToastView: View {
    let toast: Toast
    var onAction: () -> Void = {}
    /// The second pill's (V1.2: History).
    var onSecond: () -> Void = {}
    /// In a narrow column (the sidebar) the text wraps onto more lines instead of being cut.
    var wraps = false

    var body: some View {
        HStack(spacing: 10) {
            if toast.dot {
                Circle().fill(Theme.done).frame(width: 7, height: 7).accessibilityHidden(true)
            }
            Text(toast.text)
                .font(TypeScale.body)
                .foregroundStyle(Theme.onToast)
                .lineLimit(wraps ? nil : 1)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: wraps)
                .frame(maxWidth: wraps ? .infinity : nil, alignment: .leading)
            if let action = toast.action {
                Button(action: onAction) {
                    Text([action, toast.key].compactMap { $0 }.joined(separator: " "))
                        .font(TypeScale.chip)
                        .foregroundStyle(Theme.coralOnToast)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Theme.onToast.opacity(0.10), in: .rect(cornerRadius: 7))
                        .contentShape(.rect)
                }
                .buttonStyle(PressStyle())
                .fixedSize()
            }
            if let second = toast.second {
                Button(action: onSecond) {
                    Text(second)
                        .font(TypeScale.chip)
                        .foregroundStyle(Theme.onToast)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Theme.onToast.opacity(0.10), in: .rect(cornerRadius: 7))
                        .contentShape(.rect)
                }
                .buttonStyle(PressStyle())
                .fixedSize()
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, toast.action == nil ? 14 : 10)
        .padding(.vertical, 10)
        .background(Theme.toast, in: .rect(cornerRadius: 12))
        .shadow(color: Theme.toastShadow, radius: 14, y: 6)
    }
}
