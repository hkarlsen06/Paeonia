import SwiftUI
import UIKit

extension View {
    /// Goes on the tabs. When an iPhone Duo is unfolded, iOS 27.2 lays its tab bar over the whole window for a
    /// moment, and now and then leaves it there. The front tab then has no room: the camera's buttons went off
    /// the screen, and the bar slid to the edge. One more layout puts the bar right.
    func laysOutTabBarAfterFold() -> some View {
        background { TabBarAfterFold().accessibilityHidden(true) }
    }
}

private struct TabBarAfterFold: UIViewRepresentable {
    func makeUIView(context _: Context) -> SizeView {
        let view = SizeView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_: SizeView, context _: Context) {}

    final class SizeView: UIView {
        private var size = CGSize.zero

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.size != size else { return }
            size = bounds.size
            // iOS puts the bar right by itself in this pass, or not at all.
            DispatchQueue.main.async { [weak self, size] in
                guard let self, bounds.size == size else { return }
                Self.layOutCoveringBar()
            }
        }

        private static func layOutCoveringBar() {
            guard let tabs = PartnerOverlayCovers.tabs, let view = tabs.viewIfLoaded, !view.bounds.isEmpty,
                  tabs.tabBar.frame.contains(view.bounds) else { return }
            view.setNeedsLayout()
            view.layoutIfNeeded()
        }
    }
}
