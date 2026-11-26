import SwiftUI
import UIKit

/// The signed-out flow: welcome, then the start date and the first drawing for someone
/// starting a couple, then sign-in. Only the welcome screen shows the logo. The later
/// steps share one `PaeoniaScreenFrame`, which has none, so its glow stays while only
/// their content crossfades. The drawing canvas fills the screen and has its own
/// background, so it sits over the frame and fades in slower than the other steps,
/// rising out of the glow instead of snapping over it, with its canvas and then its
/// tools rising in. It is built out of sight before it shows, because the first build
/// holds the main thread for most of a second on the simulator, so that freeze lands
/// on a still screen instead of in the fade.
///
/// A sent drawing travels into sign-in. A picture of it covers the canvas while the
/// canvas fades out under it, then glides to the widget's place on a Home Screen
/// picture. The Home Screen and the rest of sign-in come in as it nearly lands, and the
/// widget around the drawing once it has. Under Reduce Motion the canvas and sign-in
/// only crossfade.
struct WelcomeFlowView: View {
    let model: WelcomeFlowModel
    let isWorking: Bool
    let signingInWith: AuthProvider?
    let pendingInviteCode: String?
    let onAppleSignIn: () -> Void
    let onGoogleSignIn: () -> Void
    let onSendEmailCode: (String) async -> EmailSignInError?
    let onVerifyEmailCode: (String) async -> EmailSignInError?
    /// Saves a partner's invite code, which moves the flow to sign-in for joining.
    let onSubmitInviteCode: (String) -> Void
    let onForgetInviteCode: () -> Void

    /// The sent drawing, from the canvas until sign-in for starting goes away.
    @State private var handOff: DrawingHandOff?
    /// The drawing screen is built out of sight, ahead of the drawing step.
    @State private var isCanvasPrepared = false
    /// After a send the canvas stays while sign-in is built under it, then fades out, and
    /// goes away once it has, because removing it with a transition cut it from the
    /// screen in one frame.
    @State private var canvasExit: CanvasExit?
    /// Each Back shows its step as a new screen. Back from the drawing while it faded in
    /// brought back the start date step that was still fading out, as it was: with its
    /// days count gone and no calendar.
    @State private var backCount = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if model.step == .welcome {
                WelcomeView(model: model, onSubmitInviteCode: onSubmitInviteCode)
                    .transition(.opacity)
            } else {
                PaeoniaScreenFrame {
                    ZStack(alignment: .top) {
                        framedStep
                            .id(backCount)
                    }
                }
                .transition(.opacity)
            }

            if isDrawingStep || isCanvasPrepared || canvasExit != nil {
                FirstDrawingCanvas(
                    drawingViewModel: model.drawingViewModel(),
                    onBack: back,
                    isShown: isDrawingStep || canvasExit != nil,
                    onLanded: carry,
                    onFinish: model.finishDrawing
                )
                .opacity(isDrawingStep || canvasExit == .holding ? 1 : 0)
                .allowsHitTesting(isDrawingStep)
                .accessibilityHidden(!isDrawingStep)
                .transition(.opacity)
            }
        }
        .animation(isDrawingStep ? Self.drawingFade : PaeoniaMotion.meaningfulMoment, value: model.step)
        .overlayPreferenceValue(WidgetHomeScreenMockDrawingSlot.self) { slot in
            GeometryReader { proxy in
                if let handOff, handOff.arrival < .landed {
                    let frame = flightFrame(of: handOff, slot: slot.map { proxy[$0] }, in: proxy.frame(in: .global))
                    FlyingDrawing(drawing: handOff.drawing, showsBorder: handOff.arrival == .onCanvas)
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
        .onChange(of: model.step) { _, step in
            isCanvasPrepared = false
            if step != .signIn(.start) {
                handOff = nil
            }
        }
        // A code from the welcome step, the sign-in step, or an invite link.
        .onAppear {
            if pendingInviteCode != nil {
                model.inviteCodeSaved()
            }
        }
        .onChange(of: pendingInviteCode) { _, code in
            if code != nil {
                model.inviteCodeSaved()
            }
        }
    }

    private var isDrawingStep: Bool {
        model.step == .drawing
    }

    @ViewBuilder
    private var framedStep: some View {
        switch model.step {
        case .welcome:
            EmptyView()
        case .startDate:
            WelcomeStartDateStep(
                savedDate: model.savedStartDate,
                onBack: back,
                onSave: model.saveStartDate,
                onSkip: { prepareCanvas(then: model.skipStartDate) },
                onCountHeld: { isCanvasPrepared = true },
                onFinish: model.finishStartDate
            )
            .transition(.opacity)
        case .drawing:
            EmptyView()
        case let .signIn(mode):
            WelcomeSignInStep(
                mode: mode,
                isWorking: isWorking,
                signingInWith: signingInWith,
                onBack: back,
                onAppleSignIn: onAppleSignIn,
                onGoogleSignIn: onGoogleSignIn,
                onSendEmailCode: onSendEmailCode,
                onVerifyEmailCode: onVerifyEmailCode,
                onSubmitInviteCode: onSubmitInviteCode,
                drawing: handOff?.drawing,
                arrival: handOff?.arrival ?? .landed
            )
            .transition(.opacity)
        }
    }

    private static let drawingFade = PaeoniaMotion.easeOut(duration: 0.7)
    /// The picture's trip from the canvas to the widget. A spring covers most of it
    /// early, so the picture is about the widget's size and inside the Home Screen's
    /// outline by the time that comes in.
    private static let glide = Animation.spring(duration: 0.65, bounce: 0)

    // MARK: Carrying the drawing

    private func carry(_ drawing: UIImage, from canvas: CGRect) {
        let handOff = DrawingHandOff(drawing: drawing, origin: canvas, arrival: reduceMotion ? .landed : .onCanvas)
        self.handOff = handOff
        canvasExit = .holding
        model.finishDrawing()
        Task {
            // Ends only once sign-in's first build has let go of the main thread, so its
            // freeze lands while the picture still covers a canvas that looks the same.
            try? await Task.sleep(for: .milliseconds(50))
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
                    advance(handOff.id, to: .gliding)
                } completion: {
                    advance(handOff.id, to: .landed)
                }
            }
            // The spring has covered nearly all of the way by then, so the Home Screen
            // starts to show only behind a picture about the size of the widget.
            try? await Task.sleep(for: .seconds(0.4))
            advance(handOff.id, to: .settling)
            // Taking the drawing screen down costs a frame, so it waits until sign-in
            // has come in.
            try? await Task.sleep(for: .seconds(1))
            canvasExit = nil
        }
    }

    /// Moves the drawing on, unless it has gone further or another send replaced it.
    private func advance(_ id: UUID, to arrival: FirstDrawingArrival) {
        guard let handOff, handOff.id == id, handOff.arrival < arrival else {
            return
        }
        self.handOff?.arrival = arrival
    }

    /// The picture covers the canvas until it sets off, and then the widget's drawing.
    /// `space` is the overlay's frame in the window.
    private func flightFrame(of handOff: DrawingHandOff, slot: CGRect?, in space: CGRect) -> CGRect {
        if handOff.arrival > .onCanvas, let slot {
            return slot
        }
        return handOff.origin.offsetBy(dx: -space.minX, dy: -space.minY)
    }

    private func back() {
        switch model.step {
        case .signIn(.start):
            prepareCanvas(then: goBack)
        case .drawing:
            // The canvas fades out before it goes, like after a send.
            canvasExit = .fading
            goBack()
            Task {
                try? await Task.sleep(for: .seconds(PaeoniaMotion.motionSlow))
                if canvasExit == .fading, !isDrawingStep {
                    canvasExit = nil
                }
            }
        default:
            goBack()
        }
    }

    private func goBack() {
        backCount += 1
        model.back(onForgetInviteCode: onForgetInviteCode)
    }

    /// Builds the drawing screen out of sight, then moves on. The sleep ends only once
    /// the build has let go of the main thread.
    private func prepareCanvas(then moveOn: @escaping () -> Void) {
        isCanvasPrepared = true
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            moveOn()
        }
    }
}

private enum CanvasExit {
    case holding
    case fading
}

/// A sent first drawing on its way from the canvas to sign-in.
private struct DrawingHandOff {
    let id = UUID()
    let drawing: UIImage
    /// The canvas square in the window.
    let origin: CGRect
    var arrival: FirstDrawingArrival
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
