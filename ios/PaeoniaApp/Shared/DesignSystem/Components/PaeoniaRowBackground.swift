import SwiftUI
import UIKit

extension View {
    /// Fills the rows of a `paeoniaGroupedList` and rounds each group with the corner of the app's
    /// cards. iOS rounds them with 26, which turns a group of one row into a pill. `overlay` lies on the
    /// fill, under the row's own content.
    package func paeoniaRowBackground(
        _ fill: Color = .paeoniaSurfacePrimary, @ViewBuilder overlay: () -> some View = { EmptyView() }
    ) -> some View {
        listRowBackground(fill.overlay(content: overlay).background { PaeoniaRowCorner() })
    }
}

/// Swaps the corner iOS gives the row it is drawn in, and leaves iOS to choose which corners are
/// round. Without a cell around it, the row keeps iOS's corner.
private struct PaeoniaRowCorner: UIViewRepresentable {
    func makeUIView(context _: Context) -> PaeoniaRowCornerView { PaeoniaRowCornerView() }
    func updateUIView(_ view: PaeoniaRowCornerView, context _: Context) { view.roundCell() }
}

private final class PaeoniaRowCornerView: UIView {
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { roundCell() }
    }

    /// Reading the cell's corners here makes iOS lay this view out again when it changes them, in
    /// the same frame.
    override func layoutSubviews() {
        super.layoutSubviews()
        roundCell()
    }

    func roundCell() {
        let ancestors = sequence(first: self as UIView, next: \.superview)
        guard let cell = ancestors.lazy.compactMap({ $0 as? UICollectionViewCell }).first else { return }
        func radius(_ corner: UIRectCorner) -> UICornerRadius? {
            cell.effectiveRadius(corner: corner) > 0 ? .fixed(PaeoniaRadius.card) : nil
        }
        let corners = UICornerConfiguration.corners(
            topLeftRadius: radius(.topLeft), topRightRadius: radius(.topRight),
            bottomLeftRadius: radius(.bottomLeft), bottomRightRadius: radius(.bottomRight))
        guard cell.cornerConfiguration != corners else { return }

        let isOnScreen = cell.layer.presentation() != nil
        let isMoving = cell.layer.animationKeys()?.isEmpty == false
        if isOnScreen, UIView.inheritedAnimationDuration > 0 {
            // A row that becomes the last one grows its corner together with iOS's own change.
            cell.cornerConfiguration = corners
        } else if isMoving, !cell.configurationState.isSwiped {
            // iOS may already have started a glide to its own corner. Only a new animation replaces
            // it, so this one is over after a frame. iOS turns animations off around some of these.
            let areAnimationsEnabled = UIView.areAnimationsEnabled
            UIView.setAnimationsEnabled(true)
            UIView.animate(
                withDuration: 0.001, delay: 0,
                options: [.overrideInheritedDuration, .overrideInheritedCurve, .overrideInheritedOptions]
            ) { cell.cornerConfiguration = corners }
            UIView.setAnimationsEnabled(areAnimationsEnabled)
        } else {
            // iOS sets the corner of a swiped row again in every frame.
            UIView.performWithoutAnimation { cell.cornerConfiguration = corners }
        }
    }
}
