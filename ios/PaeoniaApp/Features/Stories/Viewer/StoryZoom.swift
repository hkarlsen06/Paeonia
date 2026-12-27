import Observation
import SwiftUI

/// The pinch zoom of the story on screen. Its story pauses while it is zoomed.
@Observable
final class StoryZoom {
    @ObservationIgnored let controls = PaeoniaImageZoomController()
    /// The picture is larger than it is at rest.
    var isZoomed = false
    /// Two fingers have zoomed in the touch on screen, until the next touch. It is no tap or drag
    /// then, even when it ends with the picture at rest.
    @ObservationIgnored var isPinching = false

    /// The touch on screen zooms or moves the picture, so it does nothing to the story.
    var ownsTouch: Bool { isZoomed || isPinching }
}

/// A story's photo or video, which a pinch zooms. Words and drawings are part of the picture, so
/// they zoom with it. It has no double tap, because every tap to the next story would wait for it.
struct StoryZoomableMedia: View {
    let content: PaeoniaZoomableContent
    let fills: Bool
    let zoom: StoryZoom

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        PaeoniaZoomableMediaView(
            content: content,
            isActive: true,
            controls: zoom.controls,
            onZoomStateChanged: { isZoomed in
                withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) { zoom.isZoomed = isZoomed }
            },
            doubleTapZooms: false,
            fills: fills,
            onPinchChanged: { if $0 { zoom.isPinching = true } }
        )
        // The next story starts at rest.
        .onDisappear { zoom.isZoomed = false }
        .accessibilityHidden(true)
    }
}
