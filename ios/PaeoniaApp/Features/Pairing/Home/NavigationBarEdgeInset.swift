import SwiftUI
import UIKit

extension View {
    /// Pads the sides out to where a navigation bar puts its items on this phone, for a row
    /// that stands in for a bar. `alreadyPadded` is the padding the row already has from its
    /// container. The bar keeps its items 16 points from the edge on most iPhones and 20 on
    /// the widest, so a fixed number lines up on one phone and shifts on the other.
    func navigationBarEdgeInset(alreadyPadded: CGFloat) -> some View {
        modifier(NavigationBarEdgeInsetModifier(alreadyPadded: alreadyPadded))
    }
}

private struct NavigationBarEdgeInsetModifier: ViewModifier {
    let alreadyPadded: CGFloat
    @State private var inset: CGFloat = 16

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, inset - alreadyPadded)
            .background {
                SystemMarginReader { inset = $0 }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}

/// Reports the smallest side margin UIKit gives a screen on this device, which is where a
/// navigation bar puts its items.
private struct SystemMarginReader: UIViewRepresentable {
    let onChange: (CGFloat) -> Void

    func makeUIView(context: Context) -> ReaderView {
        ReaderView()
    }

    func updateUIView(_ view: ReaderView, context: Context) {
        view.onChange = onChange
    }

    final class ReaderView: UIView {
        var onChange: ((CGFloat) -> Void)?
        private var reported: CGFloat?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            report()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            report()
        }

        private func report() {
            guard let margins = window?.rootViewController?.systemMinimumLayoutMargins else { return }
            let inset = max(margins.leading, margins.trailing)
            guard inset != reported else { return }
            reported = inset
            // UIKit calls these while SwiftUI lays the view out, so the state changes after.
            Task { @MainActor [onChange] in onChange?(inset) }
        }
    }
}
