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
    let pendingInvite: PendingJoinInvite?
    let onAppleSignIn: () -> Void
    let onGoogleSignIn: () -> Void
    let onSendEmailCode: (String) async -> EmailSignInError?
    let onVerifyEmailCode: (String) async -> EmailSignInError?
    /// Saves a partner's invite code, which moves the flow to sign-in for joining.
    let onSubmitInviteCode: (PendingJoinInvite) -> Void
    let onForgetInviteCode: () -> Void

    /// The sent drawing, from the canvas until sign-in for starting goes away.
    @State private var flight = DrawingFlight()
    /// The drawing screen is built out of sight, ahead of the drawing step.
    @State private var isCanvasPrepared = false
    @State private var preparingFrom: WelcomeStep?
    /// Each Back shows its step as a new screen. Back from the drawing while it faded in
    /// brought back the start date step that was still fading out, as it was: with its
    /// days count gone and no calendar.
    @State private var backCount = 0
    @State private var showsRestoreSetup = false

    var body: some View {
        DrawingFlightStage(
            flight: flight, isCanvasOpen: isDrawingStep, isCanvasPrepared: isCanvasPrepared || preparingFrom != nil
        ) {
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
        } canvas: { isShown in
            FirstDrawingCanvas(
                drawingViewModel: model.drawingViewModel(),
                purpose: .waitsForPartner,
                flight: flight,
                onBack: back,
                isShown: isShown,
                onSent: { _ in model.finishDrawing() }
            )
        }
        .animation(isDrawingStep ? Self.drawingFade : PaeoniaMotion.meaningfulMoment, value: model.step)
        .task(id: preparingFrom) { await moveToPreparedCanvas() }
        .onChange(of: model.step) { _, step in
            isCanvasPrepared = false
            preparingFrom = nil
            if step != .signIn(.start) {
                flight.reset()
            }
        }
        // A code from the welcome step, the sign-in step, or an invite link.
        .onAppear {
            // The preceding session may have expired while the app was closed.
            if model.interruptedByInvite, model.inviterSetup != nil { model.sessionEnded() }
            if pendingInvite != nil {
                model.inviteCodeSaved()
            }
        }
        .alert(Text(.welcomeResumeTitle), isPresented: $showsRestoreSetup) {
            Button(action: goBack) { Text(.welcomeResumeRestore) }
            Button(role: .destructive) {
                model.discardInterruptedSetup()
                goBack()
            } label: { Text(.welcomeResumeDiscard) }
            Button(role: .cancel) {} label: { Text(.commonCancel) }
        } message: {
            Text(.welcomeResumeMessage)
        }
        .onChange(of: pendingInvite) { _, code in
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
                onSkip: { preparingFrom = .startDate },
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
                pendingInvite: pendingInvite,
                drawing: flight.drawing,
                arrival: flight.arrival
            )
            .transition(.opacity)
        }
    }

    private static let drawingFade = PaeoniaMotion.easeOut(duration: 0.7)

    private func back() {
        switch model.step {
        case .signIn(.start):
            preparingFrom = .signIn(.start)
        case .signIn(.joining) where model.interruptedByInvite:
            showsRestoreSetup = true
        default:
            goBack()
        }
    }

    private func goBack() {
        backCount += 1
        model.back(onForgetInviteCode: onForgetInviteCode)
    }

    /// Wait for the canvas to build once. A second tap can't queue another Back, and
    /// an incoming invite can replace the step while the canvas is getting ready.
    private func moveToPreparedCanvas() async {
        guard let source = preparingFrom else { return }
        try? await Task.sleep(for: .milliseconds(50))
        guard !Task.isCancelled, model.step == source else { return }
        switch source {
        case .startDate: model.skipStartDate()
        case .signIn(.start): goBack()
        default: break
        }
    }
}
