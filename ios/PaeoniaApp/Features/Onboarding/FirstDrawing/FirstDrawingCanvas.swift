import SwiftUI
import UIKit

/// The first drawing for the partner's Home Screen, on the same drawing screen used
/// every day, in the steps before the paywall (`InviterSetupView`) for someone who
/// signed in without making one. Send saves it on this phone and then shows it landing
/// on a picture of a Home Screen. It goes out from the invite screen. A drawing is
/// needed to go on. Someone starting a couple makes it before sign-in instead, where
/// `WelcomeFlowView` carries it from the canvas onto the sign-in step.
///
/// The canvas fills the screen, so it sits over the frame instead of in it, and fades
/// out over the frame's glow as the picture fades in.
struct FirstDrawingStep: View {
    let drawingViewModel: WidgetDrawingViewModel
    let onFinish: () -> Void

    @State private var landedDrawing: UIImage?
    @State private var flight = DrawingFlight()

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
                purpose: .waitsForPartner,
                flight: flight,
                onBack: nil,
                onSent: { picture in
                    if let picture {
                        landedDrawing = picture
                    } else {
                        onFinish()
                    }
                }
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

/// What the first drawing is for. It decides the empty canvas's hint, whether a drawing
/// already saved offers Continue, and the Back button's identifier.
enum FirstDrawingPurpose {
    /// Before there is a partner. It is saved on this phone and comes back on the canvas,
    /// so an unchanged saved drawing offers Continue.
    case waitsForPartner
    /// Back to the partner who drew first, after pairing. A canvas that loaded the
    /// couple's last drawing would offer to continue with the partner's drawing, so
    /// this one never offers Continue.
    case drawsBack(partnerName: String)

    fileprivate var hint: LocalizedStringResource {
        switch self {
        case .waitsForPartner: .firstDayDrawingHint
        case let .drawsBack(partnerName): .onboardingFirstDayDrawBackHint(partnerName)
        }
    }

    fileprivate var backIdentifier: String {
        switch self {
        case .waitsForPartner: "welcome.drawing.back"
        case .drawsBack: "postPairing.drawing.back"
        }
    }

    fileprivate var offersContinue: Bool {
        switch self {
        case .waitsForPartner: true
        case .drawsBack: false
        }
    }

    /// The title over the landed drawing.
    var landedTitle: LocalizedStringResource {
        switch self {
        case .waitsForPartner: .welcomeDrawingLandedTitle
        case let .drawsBack(partnerName): .onboardingFirstDayDrawingLandedTitle(partnerName)
        }
    }

    /// The landed drawing's Continue.
    var landedContinueIdentifier: String {
        switch self {
        case .waitsForPartner: "inviterSetup.landed.continue"
        case .drawsBack: "postPairing.landed.continue"
        }
    }
}

/// The drawing screen of the first drawing. A send saves the drawing on this phone,
/// marked as the first drawing that waits, launches `flight` from the canvas square
/// with a picture of it (a crossfade only under Reduce Motion), and then calls `onSent`
/// with the picture, or with nil when there is no picture to show and nothing flies.
/// The flight starts first, so the owner can change the steps under the canvas, which
/// still holds.
///
/// A drawing sent before comes back on the canvas after going back from sign-in or an
/// app kill. Send waits for a change, so Continue goes on with it as a send does.
struct FirstDrawingCanvas: View {
    let drawingViewModel: WidgetDrawingViewModel
    let purpose: FirstDrawingPurpose
    let flight: DrawingFlight
    /// Nil hides Back.
    let onBack: (() -> Void)?
    /// False keeps the canvas and its tools low and out of sight, for a screen built
    /// ahead of time. Turning it true rises them in.
    var isShown = true
    let onSent: (UIImage?) -> Void

    /// A send started on this screen, which moves on by itself once it is done.
    @State private var isSendingHere = false
    @State private var canvasFrame: CGRect = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                emptyCanvasHint: purpose.hint,
                isRisenIn: isShown,
                onSentDrawing: drawingSaved,
                onCanvasFrameChange: { canvasFrame = $0 }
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
                .accessibilityIdentifier(purpose.backIdentifier)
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
        purpose.offersContinue && !isSendingHere && drawingViewModel.delivery == .idle
            && drawingViewModel.canClear && !drawingViewModel.hasUnsavedEdits
    }

    private func drawingSaved() {
        guard let image = drawingViewModel.widgetImage else {
            onSent(nil)
            return
        }
        flight.launch(image, from: canvasFrame, reduceMotion: reduceMotion)
        onSent(image)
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
