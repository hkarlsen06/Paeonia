import SwiftUI

/// What stays while the call's controls hide, and where it falls to, as the person sees the screen: the photo
/// button into the top trailing corner, a preview into its corner, the pill that says where the partner is and
/// the zoom slider onto the bottom edge, while the status bar hides. Each is drawn by a different view (the top
/// bar, the stage, the bottom rows, the turned HUD), so the numbers live here.
nonisolated struct CallKept: Equatable, Sendable {
    /// The photo button stays.
    var capture: Bool
    /// The person's camera group stays, the zoom slider of their back camera with the flashlight and the flip
    /// button, while that camera is one of the screen's big pictures. Over a preview it hides with the rest,
    /// because the pill then takes the bottom edge below the faces.
    var slider: Bool
    /// How much of the bottom edge a pill that the previews would share it with takes, which lifts them above
    /// it.
    var pillClearance: CGFloat = 0
    /// Where the camera group, and the pill above it, center along the bottom edge, from the leading edge as the
    /// person sees the screen (`CallHiddenCorners.center`). Nil is the middle, where a pill without the group
    /// always sits.
    var center: CGFloat?
    /// The pill on the bottom edge, its tap margin included, or zero while none shows there.
    var pill: CGSize = .zero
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
    /// Between the photo button and a preview or an inset under it, and between the inset and the group or
    /// the pill on the bottom edge, so each stands apart as the camera row does from the call's buttons.
    static let clearance = PaeoniaSpacing.space16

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

    /// The room the previews leave while the controls hide, on screen: `edge` from every side of the display,
    /// because the status bar hides too, and then, as the person sees the screen, clear of the photo button
    /// when the previews are in the top trailing corner, and above the zoom slider and any pill they would
    /// share the bottom with. `corner` is the previews' corner as the person sees it.
    static func margins(
        corner: CallPreviewCorner, turn: CallTurn, kept: CallKept, screen: CGSize
    ) -> EdgeInsets {
        var seen = EdgeInsets(top: edge, leading: edge, bottom: edge, trailing: edge)
        if kept.capture, corner == CallPreviewCorner(vertical: .top, horizontal: .trailing) {
            seen.top = captureInset(displayRadius: CallDisplayCorner.radius(of: screen)) + button + clearance
        }
        seen.bottom += (kept.slider ? sliderRoom : 0) + kept.pillClearance
        return turn.onScreen(seen)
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

    /// What stays on the bottom edge of `seen` while the controls hide, as the person sees it: the camera
    /// group, and the pill's capsule centered above it or in the middle, which the inset keeps `clearance` above.
    static func bottomEdge(_ kept: CallKept, seen: CGSize) -> [CGRect] {
        let center = kept.slider ? kept.center ?? seen.width / 2 : seen.width / 2
        var bottom = seen.height - edge
        var stays: [CGRect] = []
        if kept.slider {
            let length = groupLength(screen: seen)
            stays.append(CGRect(x: center - length / 2, y: bottom - button, width: length, height: button))
            bottom -= sliderRoom
        }
        if kept.pill.width > 0 {
            let capsule = kept.pill.height - 2 * PresencePlacePill.tapMargin
            stays.append(CGRect(
                x: center - kept.pill.width / 2, y: bottom - capsule, width: kept.pill.width, height: capsule))
        }
        return stays
    }
}
