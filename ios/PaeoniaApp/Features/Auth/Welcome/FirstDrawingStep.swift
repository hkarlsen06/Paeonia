import SwiftUI
import UIKit

/// The first drawing for the partner's Home Screen, on the same drawing screen used
/// every day. Send saves it on this phone and then shows it landing on a picture of a
/// Home Screen. It goes out from the invite screen. A drawing is needed to go on.
///
/// Someone starting a couple makes it before sign-in, from the welcome flow, with Back
/// to the start date. Someone who signed in another way makes it in the steps before
/// the paywall (`InviterSetupView`), where nothing comes before it, so `onBack` is nil.
struct FirstDrawingStep: View {
    let drawingViewModel: WidgetDrawingViewModel
    let onBack: (() -> Void)?
    let onFinish: () -> Void

    /// The sent drawing, once it shows on the Home Screen picture.
    @State private var landedDrawing: UIImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let landedDrawing {
                PaeoniaScreenFrame {
                    landedStep(landedDrawing)
                }
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .trailing)))
            } else {
                canvasScreen
                    .transition(.opacity)
            }
        }
        .animation(PaeoniaMotion.meaningfulMoment, value: landedDrawing != nil)
    }

    /// The drawing is saved on this phone and marked as the first drawing that waits.
    private func drawingSaved() {
        landedDrawing = drawingViewModel.widgetImage
        if landedDrawing == nil {
            onFinish()
        }
    }

    private var canvasScreen: some View {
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
            .toolbar {
                if let onBack {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(action: onBack) {
                            Image(systemName: "chevron.left")
                        }
                        .accessibilityLabel(Text(.onboardingStartDateBackButton))
                        .accessibilityIdentifier("welcome.drawing.back")
                    }
                }
            }
        }
    }

    /// The Home Screen picture and its two lines sit together in the middle of the
    /// height, with the picture as large as fits. When they do not fit, such as at large
    /// text sizes, the content scrolls with a smaller picture.
    private func landedStep(_ drawing: UIImage) -> some View {
        ViewThatFits(in: .vertical) {
            landedContent(drawing, fillsHeight: true)

            ScrollView {
                landedContent(drawing, fillsHeight: false)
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

    private func landedContent(_ drawing: UIImage, fillsHeight: Bool) -> some View {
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
