import SwiftUI

/// Offers its content the first screen's height, because a scroll view offers none, and takes
/// the height the content then needs, so an offer taller than the screen scrolls.
struct FirstScreenOffer: Layout {
    let height: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: height)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

extension View {
    /// Laid out, so nothing moves when it shows. `accessibilityHidden` and a clear opacity left
    /// a held button reachable to UI tests when tried, and `hidden()` did not.
    func paywallArrivalHold(_ isHeld: Bool) -> some View {
        ZStack {
            if isHeld {
                hidden()
            } else {
                transition(.opacity)
            }
        }
        .animation(PaeoniaMotion.stateChange, value: isHeld)
    }
}
