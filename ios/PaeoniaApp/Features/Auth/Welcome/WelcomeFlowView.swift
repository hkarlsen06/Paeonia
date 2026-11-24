import SwiftUI

/// The signed-out flow: welcome, then the start date and the first drawing for someone
/// starting a couple, then sign-in. Steps crossfade. Only the welcome screen shows the
/// logo, and every later step sits in `PaeoniaScreenFrame`, which has none. The
/// drawing screen fills the screen and has its own background, so it fades in slower
/// than the other steps, rising out of the glow instead of snapping over it. A fade
/// only, so Reduce Motion needs no branch.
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

    var body: some View {
        ZStack {
            stepView
        }
        .animation(model.step == .drawing ? Self.drawingFade : PaeoniaMotion.meaningfulMoment, value: model.step)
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

    @ViewBuilder
    private var stepView: some View {
        switch model.step {
        case .welcome:
            WelcomeView(model: model, onSubmitInviteCode: onSubmitInviteCode)
                .transition(.opacity)
        case .startDate:
            PaeoniaScreenFrame {
                WelcomeStartDateStep(
                    onBack: back,
                    onSave: model.saveStartDate,
                    onSkip: model.skipStartDate,
                    onFinish: model.finishStartDate
                )
            }
            .transition(.opacity)
        case .drawing:
            FirstDrawingStep(drawingViewModel: model.drawingViewModel(), onBack: back, onFinish: model.finishDrawing)
                .transition(.opacity)
        case let .signIn(mode):
            PaeoniaScreenFrame {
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
            }
            .transition(.opacity)
        }
    }

    private static let drawingFade = PaeoniaMotion.easeOut(duration: 0.7)

    private func back() {
        model.back(onForgetInviteCode: onForgetInviteCode)
    }
}
