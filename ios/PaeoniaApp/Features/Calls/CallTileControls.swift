import SwiftUI

/// The flip button and the zoom control inside the half of the screen that shows this person's both
/// cameras, in the picture's bottom corner and bottom middle, as in FaceTime. On a phone held on its side
/// that middle is where the flashlight button sits over the half, so the zoom takes the other corner.
struct CallTileControls: View {
    /// The back camera's zoom, while it is the main picture.
    let zoom: CameraZoom?
    let isSideways: Bool
    let setZoom: (Double) -> Void
    let flip: () -> Void

    var body: some View {
        ZStack {
            CallFlipButton(flip: flip)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            if let zoom {
                CallTileZoomButton(zoom: zoom, setZoom: setZoom)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isSideways ? .bottomTrailing : .bottom)
            }
        }
        .padding(PaeoniaSpacing.space8)
    }
}

/// The zoom as a number on a glass circle, like the flip button. A tap goes to the next stop, as the
/// Camera app's lens buttons do.
private struct CallTileZoomButton: View {
    let zoom: CameraZoom
    let setZoom: (Double) -> Void

    private static let size: CGFloat = 32

    var body: some View {
        Button { setZoom(zoom.nextStop) } label: {
            Text(verbatim: CameraZoom.label(zoom.factor))
                .font(PaeoniaTypography.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
                .minimumScaleFactor(0.7)
                .frame(width: Self.size, height: Self.size)
                .glassEffect(.regular.interactive(), in: Circle())
                .padding(PaeoniaSpacing.space4)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(.cameraZoom))
        .accessibilityValue(Text(verbatim: CameraZoom.label(zoom.factor)))
        .accessibilityIdentifier("calls.zoom")
    }
}
