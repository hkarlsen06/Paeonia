import SwiftUI

/// Where what stays while the call's controls hide falls to, as the person sees the screen: the photo button into
/// the top trailing corner, concentric with the display, and the camera group onto the bottom edge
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

    /// The person's camera group, as long on a turned screen as its row is upright, so its buttons keep the
    /// spacing they have there instead of moving to the ends of the long edge.
    static func groupLength(screen: CGSize) -> CGFloat {
        let row = min(min(screen.width, screen.height) - 2 * edge, PaeoniaSpacing.focusedContentWidth)
        return row - 2 * CallCameraControls.inset(rowWidth: row)
    }

    /// Where the camera group and the pill above it center along the bottom edge of `seen`, the screen as the
    /// person sees it, given how far in from its ends `room` lets the group run. Two pictures side by side put
    /// it on the gap between them, so neither face is under the pill: the screen's middle lies over the wider
    /// picture's face. Otherwise it is the middle, as upright.
    static func center(seam: CGFloat?, seen: CGSize, room: (leading: CGFloat, trailing: CGFloat)) -> CGFloat {
        let half = groupLength(screen: seen) / 2
        let (low, high) = (room.leading + half, seen.width - room.trailing - half)
        guard let seam, low <= high else { return seen.width / 2 }
        return min(max(seam, low), high)
    }
}
