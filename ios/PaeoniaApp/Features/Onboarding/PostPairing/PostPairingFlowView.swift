import SwiftUI

/// The first day sequence after the pairing celebration, for someone who joined with
/// the partner's code: unwrap what the partner made, draw one back, see it fly into the
/// widget on a Home Screen, and add the widget when it is missing. Someone who drew
/// before joining skips the drawing back and the widget. Each step crossfades into the
/// next. Both the drawing back and the widget can wait until later. The
/// drawing screen sits over the steps, so after a send it can stay while the drawing
/// leaves it, and the landed drawing and the widget step are one screen, so the Home
/// Screen stays while the how-to comes in around it. The onboarding progress bar stays
/// above the steps and fills as each one passes. The root shows this in place of the
/// tabs until `onFinish`, then opens the chosen destination. The steps fade out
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
    @State private var flight = DrawingFlight()

    var body: some View {
        DrawingFlightStage(flight: flight, isCanvasOpen: model.isDrawing) {
            ZStack {
                if let screen = model.screen {
                    screenView(screen)
                        .task(id: screen.analyticsName) { PaeoniaAnalytics.screen(screen.analyticsName) }
                        .id(screen.viewID)
                        .transition(.opacity)
                } else if model.isWaitingForGift {
                    // The gift is still loading, or the partner's phone is still wrapping it or is
                    // locked. `giftWait` ends the wait.
                    ProgressView()
                        .controlSize(.large)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .top, spacing: 0) {
                if let progress {
                    OnboardingProgressBar(fraction: progress)
                        .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
                        .contentMargins(for: .container, edges: .horizontal)
                        .padding(.top, PaeoniaSpacing.space8)
                        .transition(.opacity)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                stackContentWidth = width
            }
            // The gift swaps for the landed drawing at once under the canvas, so it never
            // shows through the canvas's fade.
            .animation(flight.coversSteps ? nil : PaeoniaMotion.meaningfulMoment, value: model.screen)
        } canvas: { _ in
            if let drawingViewModel = model.drawingViewModel {
                FirstDrawingCanvas(
                    drawingViewModel: drawingViewModel,
                    purpose: .drawsBack(partnerName: partnerName),
                    flight: flight,
                    onBack: { model.drawingClosed() },
                    onSent: model.drawingSent
                )
            }
        }
        .animation(PaeoniaMotion.meaningfulMoment, value: model.isDrawing)
        .opacity(isLeaving ? 0 : 1)
        .background { PaeoniaGlowBackground() }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            self.width = width
        }
        // A step shown before the content has its full width would animate from that
        // small size, so the first step waits until the content is as wide as this view.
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
                    onContinue: model.giftContinued,
                    onMessage: { model.leaveGift(openChat: true) },
                    onReplyLater: { model.leaveGift(openChat: false) }
                )
            }
        case let .sentDrawing(sent):
            SentDrawingStep(
                sent: sent,
                purpose: .drawsBack(partnerName: partnerName),
                upload: model.drawingViewModel,
                arrival: flight.arrival,
                authorName: currentDisplayName,
                placement: .standalone,
                onLandedContinue: model.landedContinued,
                onFinish: model.widgetNudgeFinished
            )
        }
    }

    private func showGiftFailure(_ failure: PaeoniaFailure) {
        bannerCenter.show(.error(
            title: String(localized: .onboardingFirstDayGiftFailedTitle(partnerName)),
            message: String(
                localized: failure == .offline
                    ? .onboardingFirstDayGiftFailedOfflineMessage
                    : .onboardingFirstDayGiftFailedMessage
            ),
            timing: .forFailure(failure)
        ))
    }
}
