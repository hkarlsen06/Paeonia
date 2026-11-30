import SwiftUI

/// The flip button and the zoom slider inside the picture of this person's both cameras: flip in the
/// bottom corner and the slider, the same one a lone back camera has above the call's buttons, in the
/// bottom middle, where FaceTime has its zoom. Both are as tall as the call's own buttons
/// (`PaeoniaSpacing.compactButtonHeight`) and sit the same distance from the picture's edge as those
/// buttons sit from the screen's, so on a phone on its side the chevron, flip and slider share one center
/// line along the edge.
struct CallTileControls: View {
    /// The back camera's zoom, while it is the main picture.
    let zoom: CameraZoom?
    /// How far the picture reaches past the screen's safe area and the call's own controls
    /// (`CallStageLayout.VideoTile.overhang`), which these keep out of, so they stay clear of the home
    /// indicator, the rounded corners and the call's buttons.
    let overhang: EdgeInsets
    /// How far in the call's buttons start their row above (`CallControls.circleInset`), so on an
    /// upright phone flip lines up with the flashlight button over the call's buttons. A phone on its
    /// side lines flip up with the chevron instead, so it has none.
    var leadingAlignment: CGFloat = 0
    let setZoom: (Double) -> Void
    let flip: () -> Void

    /// The slider's widest, so on a wide picture it stays a control and not a bar across it, and its
    /// narrowest in the picture's middle.
    private static let zoomWidth: ClosedRange<CGFloat> = 200...240
    private static let height = PaeoniaSpacing.compactButtonHeight
    private static let gap = PaeoniaSpacing.space8

    var body: some View {
        Group {
            if let zoom {
                // In the middle while the picture is wide enough for the slider between the flip button
                // and its width again, otherwise right after the flip button, as on a phone on its side.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Self.gap) {
                        flipButton
                        slider(zoom)
                            .frame(minWidth: Self.zoomWidth.lowerBound, maxWidth: Self.zoomWidth.upperBound)
                            .frame(maxWidth: .infinity)
                        Color.clear.frame(width: Self.height, height: 0)
                    }
                    HStack(spacing: Self.gap) {
                        flipButton
                        slider(zoom)
                    }
                }
            } else {
                flipButton
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .padding(EdgeInsets(
            top: Self.edge(overhang.top), leading: Self.edge(overhang.leading) + leadingAlignment,
            bottom: Self.edge(overhang.bottom), trailing: Self.edge(overhang.trailing)))
    }

    /// The inset from the picture's edge: how far it reaches past the call's buttons, and at least a margin.
    private static func edge(_ overhang: CGFloat) -> CGFloat {
        max(overhang, PaeoniaSpacing.space8)
    }

    private var flipButton: some View {
        CallFlipButton(flip: flip, face: Self.height, margin: 0)
    }

    private func slider(_ zoom: CameraZoom) -> some View {
        CameraZoomSlider(zoom: zoom, identifier: "calls.zoom", setZoom: setZoom, height: Self.height)
    }
}
