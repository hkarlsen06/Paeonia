import SwiftUI

/// Where what stays while the call's controls hide falls to, as the person sees the screen: the photo button into
/// the top trailing corner, concentric with the display, and the camera group down to the screen's bottom edge
/// (`CallOverlayChrome`).
nonisolated enum CallHiddenCorners {
    /// How far in from the display's edges what stays sits, which is also how far above the home indicator.
    static let edge = PaeoniaSpacing.screenHorizontalPadding
    static let button = PaeoniaSpacing.compactButtonHeight

    /// How far in from the top and trailing edges the photo button's circle sits, so it is concentric with the
    /// display's corner (never nearer than `edge`).
    static func captureInset(displayRadius: CGFloat) -> CGFloat {
        max(edge, displayRadius - button / 2)
    }

    /// Where the pill centers along the bottom edge of a screen `width` wide as seen,
    /// given how far in from its ends `room` lets something `half` wide on each side run. Two pictures side by side
    /// put it on the gap between them, so neither face is under the pill: the screen's middle lies over the wider
    /// picture's face. Otherwise it is the middle.
    static func center(
        seam: CGFloat?, width: CGFloat, room: (leading: CGFloat, trailing: CGFloat), half: CGFloat
    ) -> CGFloat {
        let (low, high) = (room.leading + half, width - room.trailing - half)
        guard let seam, low <= high else { return width / 2 }
        return min(max(seam, low), high)
    }
}
