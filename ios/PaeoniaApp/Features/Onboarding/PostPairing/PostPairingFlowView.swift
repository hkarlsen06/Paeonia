import SwiftUI

/// The first day sequence after the pairing celebration, for someone who joined with
/// the partner's code: unwrap what the partner made, draw one back, and add the widget
/// when it is missing. Someone who drew before joining skips the drawing back and the
/// widget. Each step crossfades into the next. The drawing back has no way past it,
/// and the widget can wait until later. The onboarding progress bar stays
/// above the steps and fills as each one passes. The root shows this in place of the
/// tabs until `onFinish`, and then opens today's question in place. The steps fade out
/// over the glow first, the background the question opens on, so the question seems
/// to fade in on the same screen.
struct PostPairingFlowView: View {
    let model: PostPairingFlowModel
    let partnerName: String
    let currentDisplayName: String?
    let onFinish: () -> Void

    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @State private var width: CGFloat = 0
    @State private var stackContentWidth: CGFloat = 0
    @State private var isLeaving = false

    /// Long enough to see the drawing screen say it was sent.
    private static let sentPause: Duration = .seconds(0.9)

    var body: some View {
        NavigationStack {
            ZStack {
                if let screen = model.screen {
                    screenView(screen)
                        .analyticsScreen("post_pairing_\(screen)")
                        .id(screen)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .top, spacing: 0) {
                if let progress {
                    OnboardingProgressBar(fraction: progress)
                        .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
                        .padding(.horizontal, PaeoniaSpacing.screenHorizontalPadding)
                        .padding(.top, PaeoniaSpacing.space8)
                        .transition(.opacity)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                stackContentWidth = width
            }
            // A step that changes under the drawing screen swaps at once, so going
            // back lands on it instead of watching the gift fade out.
            .animation(model.drawingViewModel == nil ? PaeoniaMotion.meaningfulMoment : nil, value: model.screen)
            .toolbarVisibility(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: drawingPresented) { drawingScreen }
        }
        .opacity(isLeaving ? 0 : 1)
        .background { PaeoniaGlowBackground() }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            self.width = width
        }
        // The navigation stack sizes its content in a few passes after it appears. A
        // step shown before the last one would animate from that small size, so the
        // first step waits until the content is as wide as this view.
        .task(id: StartKey(coupleID: model.context?.coupleID, hasFullWidth: hasFullWidth)) {
            guard hasFullWidth else {
                return
            }
            await model.start()
        }
        .onChange(of: model.isFinished) { _, isFinished in
            if isFinished {
                withAnimation(PaeoniaMotion.meaningfulMoment) {
                    isLeaving = true
                } completion: {
                    onFinish()
                }
            }
        }
        .onChange(of: model.giftFailure) { _, failure in
            guard let failure else {
                return
            }
            showGiftFailure(failure)
            model.clearGiftFailure()
        }
    }

    private var progress: Double? {
        model.onboardingStage.flatMap { stage in
            OnboardingProgress.fraction(path: .joining, stage: stage)
        }
    }

    private var hasFullWidth: Bool {
        width > 0 && abs(stackContentWidth - width) < 1
    }

    private struct StartKey: Equatable {
        let coupleID: UUID?
        let hasFullWidth: Bool
    }

    @ViewBuilder
    private func screenView(_ screen: PostPairingFlowModel.Screen) -> some View {
        switch screen {
        case .gift:
            if let gift = model.gift {
                PostPairingGiftStep(
                    model: gift,
                    partnerName: partnerName,
                    onOpen: { model.giftOpened() },
                    onDrawBack: { model.drawBack(authorName: currentDisplayName) },
                    onContinue: model.giftContinued
                )
            }
        case .widgetNudge:
            if let image = model.nudgeDrawing {
                WidgetNudgeStep(
                    drawing: image,
                    authorName: currentDisplayName,
                    placement: .standalone,
                    onFinish: { _ in model.widgetNudgeFinished() }
                )
            }
        }
    }

    @ViewBuilder
    private var drawingScreen: some View {
        if let drawingViewModel = model.drawingViewModel {
            // Looks like the first drawing screen before sign-in (`FirstDrawingCanvas`).
            WidgetDrawingView(
                viewModel: drawingViewModel,
                title: nil,
                showsHistory: false,
                showsShareButton: false,
                showsSendStatus: false,
                emptyCanvasHint: .onboardingFirstDayDrawBackHint(partnerName),
                onSentDrawing: drawingSent
            )
        }
    }

    /// Open while the drawing screen is. Going back without sending returns to the gift,
    /// and going back after a send moves on at once.
    private var drawingPresented: Binding<Bool> {
        Binding(
            get: { model.drawingViewModel != nil },
            set: { isPresented in
                if !isPresented {
                    model.drawingClosed()
                    Task { await model.moveOnAfterDrawing() }
                }
            }
        )
    }

    private func drawingSent() {
        model.drawingSent()
        Task {
            try? await Task.sleep(for: Self.sentPause)
            await model.moveOnAfterDrawing()
        }
    }

    private func showGiftFailure(_ failure: PaeoniaFailure) {
        bannerCenter.show(.error(
            title: String(localized: .onboardingFirstDayGiftFailedTitle(partnerName)),
            message: String(
                localized: failure == .offline
                    ? .onboardingFirstDayGiftFailedOfflineMessage
                    : .onboardingFirstDayGiftFailedMessage
            )
        ))
    }
}
