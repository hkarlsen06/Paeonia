import SwiftUI

/// Geometry reports the destination immediately. Send the list the height
/// along the spring as well, so a drawer cannot jump the newest message
/// ahead of the text field. Typing and the initial measurement stay instant.
struct ThreadChatComposerHeight: View, Animatable, PreferenceKey {
    var height: CGFloat

    nonisolated var animatableData: CGFloat {
        get { height }
        set { height = newValue }
    }

    var body: some View {
        Color.clear.preference(key: Self.self, value: height)
    }

    nonisolated static let defaultValue: CGFloat = 0

    nonisolated static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// The picker takes the space a docked keyboard occupies in this window.
/// Use the destination, so a drag to dismiss can't save a partial height.
struct ThreadChatKeyboardSpace: UIViewRepresentable {
    @Binding var height: CGFloat

    func makeUIView(context: Context) -> Guide { Guide() }

    func updateUIView(_ view: Guide, context: Context) {
        view.onHeightChange = { height = $0 }
    }

    final class Guide: UIView {
        var onHeightChange: ((CGFloat) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: UIResponder.keyboardWillShowNotification, object: nil)
            guard let screen = window?.windowScene?.screen else { return }
            center.addObserver(
                self, selector: #selector(keyboardWillShow), name: UIResponder.keyboardWillShowNotification,
                object: screen
            )
        }

        @objc private func keyboardWillShow(_ notification: Notification) {
            guard let screen = window?.windowScene?.screen,
                  let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
                  frame.maxY >= screen.bounds.maxY - 1 else { return }
            let area = convert(bounds, to: screen.coordinateSpace)
            guard area.maxX > frame.minX, area.minX < frame.maxX else { return }
            onHeightChange?(max(0, area.maxY - frame.minY))
        }
    }
}
