import SwiftUI
import UIKit

/// The first drawing for the partner's Home Screen, on the same drawing screen used
/// every day. Send saves it on this phone and then shows it landing on a picture of a
/// Home Screen. It goes out from the invite screen. A drawing is needed to go on.
///
/// Someone starting a couple makes it before sign-in, where `WelcomeFlowView` puts the
/// canvas and the landed picture together itself, so the picture shares the frame of
/// the steps around it. Someone who signed in another way makes it in the steps before
/// the paywall (`InviterSetupView`) through this view, without Back.
///
/// The canvas fills the screen, so it sits over the frame instead of in it, and fades
/// out over the frame's glow as the picture fades in.
struct FirstDrawingStep: View {
    let drawingViewModel: WidgetDrawingViewModel
    let onFinish: () -> Void

    @State private var landedDrawing: UIImage?

    var body: some View {
        ZStack {
            PaeoniaScreenFrame {
                if let landedDrawing {
                    FirstDrawingLanded(drawing: landedDrawing, onFinish: onFinish)
                        .transition(.opacity)
                }
            }

            FirstDrawingCanvas(
                drawingViewModel: drawingViewModel,
                onBack: nil,
                onLanded: { landedDrawing = $0 },
                onFinish: onFinish
            )
            .fadesOut(once: landedDrawing != nil)
        }
        .animation(PaeoniaMotion.meaningfulMoment, value: landedDrawing != nil)
    }
}

extension FirstDrawingCanvas {
    /// Fades the canvas out, then takes it away. A removal transition cut it from the
    /// screen in one frame instead of fading it, and a canvas only made see-through
    /// kept its toolbar in the accessibility tree.
    func fadesOut(once isGone: Bool) -> some View {
        modifier(FadeOutThenRemove(isGone: isGone))
    }
}

private struct FadeOutThenRemove: ViewModifier {
    let isGone: Bool

    @State private var isFaded = false
    @State private var isRemoved = false

    func body(content: Content) -> some View {
        Group {
            if !isRemoved {
                content
                    .opacity(isFaded ? 0 : 1)
                    .allowsHitTesting(!isFaded)
                    .accessibilityHidden(isFaded)
            }
        }
        .onChange(of: isGone) { _, isGone in
            withAnimation(PaeoniaMotion.meaningfulMoment) {
                isFaded = isGone
            } completion: {
                isRemoved = isFaded
            }
        }
    }
}

/// The drawing screen of the first drawing. A send saves the drawing on this phone,
/// marked as the first drawing that waits, and hands over the picture of it for
/// `FirstDrawingLanded`, or calls `onFinish` when there is no picture to show.
///
/// A drawing sent before comes back on the canvas after going back from sign-in or an
/// app kill. Send waits for a change, so Continue goes on with it as a send does.
struct FirstDrawingCanvas: View {
    let drawingViewModel: WidgetDrawingViewModel
    /// Nil hides Back.
    let onBack: (() -> Void)?
    let onLanded: (UIImage) -> Void
    let onFinish: () -> Void

    /// A send started on this screen, which moves on by itself once it is done.
    @State private var isSendingHere = false

    var body: some View {
        NavigationStack {
            WidgetDrawingView(
                viewModel: drawingViewModel,
                // The hint on the canvas says what to do.
                title: nil,
                showsHistory: false,
                // Nothing can be shared before there is a couple, and the send only
                // marks the drawing to go out from the invite screen.
                showsShareButton: false,
                showsSendStatus: false,
                emptyCanvasHint: .firstDayDrawingHint,
                onSentDrawing: drawingSaved
            )
            .toolbar { toolbarButtons }
            .onChange(of: drawingViewModel.delivery) { _, delivery in
                if delivery != .idle {
                    isSendingHere = true
                }
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbarButtons: some ToolbarContent {
        if let onBack {
            ToolbarItem(placement: .topBarLeading) {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                }
                .accessibilityLabel(Text(.onboardingStartDateBackButton))
                .accessibilityIdentifier("welcome.drawing.back")
            }
        }
        if showsContinue {
            ToolbarItem(placement: .confirmationAction) {
                Button(action: drawingSaved) {
                    Text(.authOnboardingCompleteButton)
                }
                .accessibilityIdentifier("welcome.drawing.continue")
            }
        }
    }

    /// The canvas holds the saved drawing, unchanged, and no send is under way.
    private var showsContinue: Bool {
        !isSendingHere && drawingViewModel.delivery == .idle
            && drawingViewModel.canClear && !drawingViewModel.hasUnsavedEdits
    }

    private func drawingSaved() {
        if let image = drawingViewModel.widgetImage {
            onLanded(image)
        } else {
            onFinish()
        }
    }
}

/// The sent first drawing on a picture of a Home Screen. The picture and its line sit
/// together in the middle of the height, with the picture as large as fits. When they
/// do not fit, such as at large text sizes, the content scrolls with a smaller picture.
/// It goes in `PaeoniaScreenFrame`.
struct FirstDrawingLanded: View {
    let drawing: UIImage
    let onFinish: () -> Void

    var body: some View {
        ViewThatFits(in: .vertical) {
            content(fillsHeight: true)

            ScrollView {
                content(fillsHeight: false)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
        }
        .paeoniaBottomBar(spacing: 0) {
            Button(action: onFinish) {
                Text(.authOnboardingCompleteButton)
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle())
            .padding(.top, PaeoniaSpacing.space12)
            .screenEntrance(order: 3)
            .onboardingBottomBarFade()
        }
    }

    private func content(fillsHeight: Bool) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: PaeoniaSpacing.space24)

            VStack(spacing: PaeoniaSpacing.space32) {
                WidgetHomeScreenMock(drawing: drawing)
                    .frame(maxWidth: fillsHeight ? 260 : 200)
                    .frame(minHeight: fillsHeight ? 320 : nil)
                    .screenEntrance(order: 1)

                VStack(spacing: PaeoniaSpacing.space8) {
                    Text(.welcomeDrawingLandedTitle)
                        .font(PaeoniaTypography.title)
                        .foregroundStyle(.paeoniaTextPrimary)
                        .accessibilityAddTraits(.isHeader)
                }
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .screenEntrance(order: 2)
            }
            // The picture takes the free height before the spacers do.
            .layoutPriority(1)

            Spacer(minLength: PaeoniaSpacing.space24)
        }
        .frame(maxWidth: .infinity)
    }
}
