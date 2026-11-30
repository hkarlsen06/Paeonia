import SwiftUI

/// The flip button and the zoom slider inside the picture of this person's both cameras: flip in the
/// bottom corner and the slider, the same one a lone back camera has above the call's buttons, in the
/// bottom middle, where FaceTime has its zoom.
struct CallTileControls: View {
    /// The back camera's zoom, while it is the main picture.
    let zoom: CameraZoom?
    /// How far the picture reaches past the screen's safe area and the call's own controls
    /// (`CallStageLayout.VideoTile.overhang`), which these keep out of, so they stay clear of the home
    /// indicator, the rounded corners and the call's buttons.
    let overhang: EdgeInsets
    let setZoom: (Double) -> Void
    let flip: () -> Void

    /// The slider's widest, so on a wide picture it stays a control and not a bar across it, and its
    /// narrowest in the picture's middle.
    private static let zoomWidth: ClosedRange<CGFloat> = 200...240

    var body: some View {
        Group {
            if let zoom {
                // In the middle while the picture is wide enough for the slider between the flip button
                // and its width again, otherwise right after the flip button, as on a phone on its side.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: PaeoniaSpacing.space8) {
                        CallFlipButton(flip: flip)
                        slider(zoom)
                            .frame(minWidth: Self.zoomWidth.lowerBound, maxWidth: Self.zoomWidth.upperBound)
                            .frame(maxWidth: .infinity)
                        Color.clear.frame(width: CallFlipButton.width, height: 0)
                    }
                    HStack(spacing: PaeoniaSpacing.space8) {
                        CallFlipButton(flip: flip)
                        slider(zoom)
                    }
                }
            } else {
                CallFlipButton(flip: flip)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .padding(EdgeInsets(
            top: PaeoniaSpacing.space8 + overhang.top, leading: PaeoniaSpacing.space8 + overhang.leading,
            bottom: PaeoniaSpacing.space8 + overhang.bottom, trailing: PaeoniaSpacing.space8 + overhang.trailing))
    }

    private func slider(_ zoom: CameraZoom) -> some View {
        CameraZoomSlider(zoom: zoom, identifier: "calls.zoom", setZoom: setZoom)
    }
}
