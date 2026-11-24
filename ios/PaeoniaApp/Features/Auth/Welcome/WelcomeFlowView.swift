import SwiftUI
import UIKit

/// The signed-out flow: welcome, then the start date and the first drawing for someone
/// starting a couple, then sign-in. Only the welcome screen shows the logo. The later
/// steps share one `PaeoniaScreenFrame`, which has none, so its glow stays while only
/// their content crossfades. The drawing canvas fills the screen and has its own
/// background, so it sits over the frame and fades in slower than the other steps,
/// rising out of the glow instead of snapping over it. Fades only, so Reduce Motion
/// needs no branch.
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

    /// The sent drawing, on the Home Screen picture that follows the canvas.
    @State private var landedDrawing: UIImage?

    var body: some View {
        ZStack {
            if model.step == .welcome {
                WelcomeView(model: model, onSubmitInviteCode: onSubmitInviteCode)
                    .transition(.opacity)
            } else {
                PaeoniaScreenFrame {
                    ZStack(alignment: .top) {
                        framedStep
                    }
                }
                .transition(.opacity)
            }

            if isDrawingStep {
                FirstDrawingCanvas(
                    drawingViewModel: model.drawingViewModel(),
                    onBack: back,
                    onLanded: { landedDrawing = $0 },
                    onFinish: model.finishDrawing
                )
                .fadesOut(once: landedDrawing != nil)
                .transition(.opacity)
            }
        }
        .animation(isDrawingStep ? Self.drawingFade : PaeoniaMotion.meaningfulMoment, value: model.step)
        .animation(PaeoniaMotion.meaningfulMoment, value: landedDrawing != nil)
        .onChange(of: model.step) { _, step in
            if step != .drawing {
                landedDrawing = nil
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
                onBack: back,
                onSave: model.saveStartDate,
                onSkip: model.skipStartDate,
                onFinish: model.finishStartDate
            )
            .transition(.opacity)
        case .drawing:
            if let landedDrawing {
                FirstDrawingLanded(drawing: landedDrawing, onFinish: model.finishDrawing)
                    .transition(.opacity)
            }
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
                loadDrawing: model.waitingDrawingImage
            )
            .transition(.opacity)
        }
    }

    private static let drawingFade = PaeoniaMotion.easeOut(duration: 0.7)

    private func back() {
        model.back(onForgetInviteCode: onForgetInviteCode)
    }
}
