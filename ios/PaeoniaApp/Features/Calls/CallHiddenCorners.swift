import SwiftUI

/// What stays while the call's controls hide, and where it falls to, as the person sees the screen: the photo
/// button into the top trailing corner, a preview into its corner, the pill that says where the partner is and
/// the zoom slider onto the bottom edge. Each is drawn by a different view (the top bar, the stage, the bottom
/// rows, the turned HUD), so the numbers live here.
nonisolated struct CallKept: Equatable, Sendable {
    /// The photo button stays.
    var capture: Bool
    /// The zoom slider of the person's back camera stays.
    var slider: Bool
    /// How much of the bottom edge a pill that the previews would share it with takes, which lifts them above
    /// it.
    var pillClearance: CGFloat = 0
}

nonisolated enum CallHiddenCorners {
    /// How far in from the display's edges the previews, the pill and the slider sit, which is also how far
    /// above the home indicator.
    static let edge = PaeoniaSpacing.screenHorizontalPadding
    static let button = PaeoniaSpacing.compactButtonHeight
    /// Between the slider and what sits above it.
    static let rowGap = PaeoniaSpacing.space16
    /// What the zoom slider takes of the bottom edge, with the gap above it.
    static let sliderRoom = button + rowGap
    private static let gap = PaeoniaSpacing.space8

    /// How far in from the top and trailing edges the photo button's circle sits, so it is concentric with the
    /// display's corner (never nearer than `edge`).
    static func captureInset(displayRadius: CGFloat) -> CGFloat {
        max(edge, displayRadius - button / 2)
    }

    /// The photo button's offset from where the top bar puts it, to its corner. `trailing` and `top` are how far
    /// in from the edges the bar puts it.
    static func captureOffset(trailing: CGFloat, top: CGFloat, displayRadius: CGFloat) -> CGSize {
        let inset = captureInset(displayRadius: displayRadius)
        return CGSize(width: trailing - inset, height: inset - top)
    }

    /// The room the previews leave while the controls hide, on screen: `edge` from the display's sides and
    /// bottom, under the status bar at the top, and then, as the person sees the screen, clear of the photo
    /// button when the previews are in the top trailing corner, and above the zoom slider and any pill they
    /// would share the bottom with. `corner` is the previews' corner as the person sees it.
    static func margins(
        safeArea: EdgeInsets, turn: CallTurn, corner: CallPreviewCorner, kept: CallKept, screen: CGSize
    ) -> EdgeInsets {
        var seen = turn.asSeen(EdgeInsets(
            top: max(safeArea.top + gap, edge), leading: safeArea.leading + edge, bottom: edge,
            trailing: safeArea.trailing + edge))
        if kept.capture, corner == CallPreviewCorner(vertical: .top, horizontal: .trailing) {
            seen.top = max(seen.top, captureInset(displayRadius: CallDisplayCorner.radius(of: screen)) + button + gap)
        }
        seen.bottom += (kept.slider ? sliderRoom : 0) + kept.pillClearance
        return turn.onScreen(seen)
    }
}
