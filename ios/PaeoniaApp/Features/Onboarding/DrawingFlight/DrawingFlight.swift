import SwiftUI
import UIKit

/// How far a sent drawing has come on its way from the canvas to the widget's drawing on a
/// `WidgetHomeScreenMock`.
enum DrawingArrival: Int, Comparable {
    /// A picture of it still covers the canvas, which fades out under it.
    case onCanvas
    /// The picture glides toward the widget's place over the plain background, so the
    /// drawing keeps the dark it had on the canvas.
    case gliding
    /// Nearly there and inside the Home Screen's outline, so the Home Screen, the
    /// headline and the buttons come in.
    case settling
    /// The widget shows the drawing itself.
    case landed

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// A sent drawing flying from its canvas into the drawing slot of the `WidgetHomeScreenMock`
/// in the steps under it. Owned as `@State` by the view that shows a `DrawingFlightStage`.
/// The screen the drawing lands on reads `arrival` to hold its rest back until `.settling`.
/// A second launch replaces the first, and every timed move checks that its flight is
/// still the current one.
@Observable
final class DrawingFlight {
    /// The drawing of the current flight, from its send until `reset`.
    var drawing: UIImage? { trip?.drawing }
    /// `.landed` when no flight is under way, so a screen without one shows at once.
    var arrival: DrawingArrival { trip?.arrival ?? .landed }
    /// The canvas still covers the steps, so a step can change under it without showing.
    var coversSteps: Bool { canvasExit == .holding }

    fileprivate var trip: Trip?
    fileprivate var canvasExit: CanvasExit?
    /// The newest launch, which stays after `reset` so its canvas still goes away.
    @ObservationIgnored private var launchID: UUID?

    /// The picture's trip from the canvas to the widget. A spring covers most of it
    /// early, so the picture is about the widget's size and inside the Home Screen's
    /// outline by the time that comes in.
    private static let glide = Animation.spring(duration: 0.65, bounce: 0)

    /// Covers the canvas with a picture of `drawing`, fades the canvas out under it, then
    /// glides the picture to the slot. Under Reduce Motion it starts at `.landed` and only
    /// fades the canvas. `canvas` is the canvas square in the window.
    func launch(_ drawing: UIImage, from canvas: CGRect, reduceMotion: Bool) {
        let trip = Trip(drawing: drawing, origin: canvas, arrival: reduceMotion ? .landed : .onCanvas)
        let id = trip.id
        self.trip = trip
        launchID = id
        canvasExit = .holding
        Task {
            // Ends only once the next step's first build has let go of the main thread, so
            // its freeze lands while the picture still covers a canvas that looks the same.
            try? await Task.sleep(for: .milliseconds(50))
            guard launchID == id else {
                return
            }
            withAnimation(PaeoniaMotion.meaningfulMoment) {
                canvasExit = .fading
            }
            if !reduceMotion {
                // The canvas's tools are mostly gone before the picture sets off.
                try? await Task.sleep(for: .seconds(0.2))
                // Hands over only once the picture holds still, which is after the Home
                // Screen has come in. A spring counts as done a little before that, when
                // the picture was still larger than the widget's drawing and the Home
                // Screen around it still see-through.
                withAnimation(Self.glide, completionCriteria: .removed) {
                    advance(id, to: .gliding)
                } completion: {
                    self.advance(id, to: .landed)
                }
            }
            // The spring has covered nearly all of the way by then, so the Home Screen
            // starts to show only behind a picture about the size of the widget.
            try? await Task.sleep(for: .seconds(0.4))
            advance(id, to: .settling)
            // Taking the drawing screen down costs a frame, so it waits until the next
            // step has come in.
            try? await Task.sleep(for: .seconds(1))
            endCanvasExit(id)
        }
    }

    /// Forgets the drawing. The canvas's exit, if one is under way, still ends.
    func reset() {
        trip = nil
    }

    /// Moves the current flight on, unless it went further or a newer launch replaced it.
    private func advance(_ id: UUID, to arrival: DrawingArrival) {
        guard let trip, trip.id == id, trip.arrival < arrival else {
            return
        }
        self.trip?.arrival = arrival
    }

    /// Ends the canvas's exit `id` started, unless a newer launch took over.
    private func endCanvasExit(_ id: UUID) {
        guard launchID == id else {
            return
        }
        canvasExit = nil
    }
}

private enum CanvasExit: Equatable {
    case holding
    case fading
}

private struct Trip {
    let id = UUID()
    let drawing: UIImage
    /// The canvas square in the window.
    let origin: CGRect
    var arrival: DrawingArrival
}

/// A flow's steps with its drawing canvas over them. The canvas takes touches and
/// VoiceOver only while `isCanvasOpen`. When it closes without a send, the canvas fades
/// out (the caller's animation fades the opacity) and goes away after `motionSlow`.
/// After a launch, the flight holds the canvas and then fades it. A removal transition
/// cut the canvas from the screen in one frame. The flying picture is drawn over
/// everything, at the canvas and then at `WidgetHomeScreenMockDrawingSlot`.
struct DrawingFlightStage<Steps: View, Canvas: View>: View {
    let flight: DrawingFlight
    let isCanvasOpen: Bool
    /// Builds the canvas out of sight ahead of its step, because its first build holds
    /// the main thread for most of a second on the simulator.
    var isCanvasPrepared = false
    @ViewBuilder let steps: () -> Steps
    /// Gets whether the canvas is meant to be seen. False only while it is prepared out of sight.
    @ViewBuilder let canvas: (_ isShown: Bool) -> Canvas

    /// Keeps a closed canvas while it fades out. True at once when the canvas opens, and
    /// false `motionSlow` after it closes.
    @State private var keepsClosedCanvas = false

    var body: some View {
        ZStack {
            steps()
                .accessibilityHidden(isCanvasOpen)

            if isCanvasPresent {
                canvas(isShown)
                    .opacity(isCanvasOpen || flight.canvasExit == .holding ? 1 : 0)
                    .allowsHitTesting(isCanvasOpen)
                    .accessibilityHidden(!isCanvasOpen)
                    .transition(.opacity)
            }
        }
        .overlayPreferenceValue(WidgetHomeScreenMockDrawingSlot.self) { slot in
            GeometryReader { proxy in
                if let trip = flight.trip, trip.arrival < .landed {
                    let frame = flightFrame(of: trip, slot: slot.map { proxy[$0] }, in: proxy.frame(in: .global))
                    FlyingDrawing(drawing: trip.drawing, showsBorder: trip.arrival == .onCanvas)
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
        .task(id: isCanvasOpen) {
            if isCanvasOpen {
                keepsClosedCanvas = true
                return
            }
            try? await Task.sleep(for: .seconds(PaeoniaMotion.motionSlow))
            if !Task.isCancelled {
                keepsClosedCanvas = false
            }
        }
    }

    private var isCanvasPresent: Bool {
        isCanvasOpen || isCanvasPrepared || keepsClosedCanvas || flight.canvasExit != nil
    }

    private var isShown: Bool {
        isCanvasOpen || keepsClosedCanvas || flight.canvasExit != nil
    }

    /// The picture covers the canvas until it sets off, and then the widget's drawing.
    /// `space` is the overlay's frame in the window.
    private func flightFrame(of trip: Trip, slot: CGRect?, in space: CGRect) -> CGRect {
        if trip.arrival > .onCanvas, let slot {
            return slot
        }
        return trip.origin.offsetBy(dx: -space.minX, dy: -space.minY)
    }
}

extension View {
    /// Fades the Home Screen in once the flying drawing has nearly landed. Fades only,
    /// because the flying picture aims at the drawing's place, and the Home Screen is
    /// there well before the picture lands in it. Slow to start, unlike other entrances,
    /// so it builds up behind the picture as the picture slows into its place. The eye is
    /// on the picture.
    func fadesInWithTheLanding(_ arrival: DrawingArrival) -> some View {
        animation(PaeoniaMotion.standardCurve(duration: 0.45)) {
            $0.opacity(arrival >= .settling ? 1 : 0)
        }
    }
}

/// The picture of the drawing that flies from the canvas to the widget. It looks like
/// the canvas where it starts, and like the widget's drawing where it lands.
private struct FlyingDrawing: View {
    let drawing: UIImage
    let showsBorder: Bool

    var body: some View {
        Image(uiImage: drawing)
            .resizable()
            .interpolation(.high)
            // The widget it flies to describes the drawing.
            .accessibilityHidden(true)
            .background(.paeoniaBackgroundPrimary)
            .clipShape(DrawingCanvasShape())
            .overlay {
                DrawingCanvasShape()
                    .stroke(.paeoniaBorder, lineWidth: PaeoniaRadius.strokeDefault)
                    .opacity(showsBorder ? 1 : 0)
            }
    }
}
