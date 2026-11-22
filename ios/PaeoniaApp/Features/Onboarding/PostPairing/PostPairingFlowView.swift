import SwiftUI

/// The first day sequence after the pairing celebration: unwrap what the partner
/// made, draw back, confirm the date, pick question time, and answer. Each step
/// crossfades into the next, and every step can be skipped. The onboarding progress
/// bar stays above the steps and fills as each one passes. The root shows this in
/// place of the tabs until `onFinish`.
struct PostPairingFlowView: View {
    let model: PostPairingFlowModel
    let partnerName: String
    let currentDisplayName: String?
    /// The couple's start date as `yyyy-MM-dd`, as the server has it now.
    let startedOn: String?
    /// This person joined with the partner's code.
    let acceptedInvite: Bool
    /// Whether the location question is still to come for this person and couple.
    var locationQuestionDue = false
    let syncAfterLocalChange: @MainActor () async -> Void
    /// The answer to the location question: true for Share.
    var onLocationAnswer: (Bool) -> Void = { _ in }
    let onFinish: (PostPairingOutcome) -> Void

    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @State private var width: CGFloat = 0
    @State private var stackContentWidth: CGFloat = 0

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
            .navigationDestination(isPresented: drawingPresented) {
                if let drawingViewModel = model.drawingViewModel {
                    WidgetDrawingView(viewModel: drawingViewModel)
                }
            }
        }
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
            await model.start(
                startedOn: startedOn,
                acceptedInvite: acceptedInvite,
                locationQuestionDue: locationQuestionDue
            )
        }
        .onChange(of: model.outcome) { _, outcome in
            if let outcome {
                onFinish(outcome)
            }
        }
        .onChange(of: model.giftFailure) { _, failure in
            guard let failure else {
                return
            }
            showGiftFailure(failure)
            model.clearGiftFailure()
        }
        .onChange(of: model.drawingViewModel?.delivery) { oldDelivery, delivery in
            // Only a send from this screen. Opening it can restore `.waiting` for
            // an older drawing that is still queued.
            guard oldDelivery == .sending, delivery == .sent || delivery == .waiting else {
                return
            }
            Task {
                try? await Task.sleep(for: Self.sentPause)
                await model.drawingSent()
            }
        }
    }

    private var progress: Double? {
        model.onboardingStage.flatMap { stage in
            OnboardingProgress.fraction(path: acceptedInvite ? .joining : .starting, stage: stage)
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
                    onLater: { model.giftLater() }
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
        case .date:
            dateStep
        case .questionTime:
            QuestionTimeStep(
                context: .paired,
                placement: .standalone,
                model: model.makeQuestionTimeModel(),
                onFinish: { _ in model.questionTimeFinished() }
            )
        case .location:
            LocationSharingPrimerView(
                partnerName: partnerName,
                onShare: { answerLocation(share: true) },
                onNotNow: { answerLocation(share: false) }
            )
        case .answerInvite:
            PostPairingAnswerInviteStep(partnerName: partnerName) { answerNow in
                model.answerInviteFinished(answerNow: answerNow)
            }
        }
    }

    @ViewBuilder
    private var dateStep: some View {
        if let ownerUserID = model.context?.currentUserID {
            PostPairingDateStep(
                startedOn: startedOn,
                partnerSetsDate: model.acceptedInvite,
                partnerName: partnerName,
                ownerUserID: ownerUserID,
                milestone: model.makeMilestoneViewModel(),
                syncAfterLocalChange: { await syncAfterLocalChange() },
                onFinish: { model.dateFinished() }
            )
        }
    }

    private func answerLocation(share: Bool) {
        onLocationAnswer(share)
        model.locationFinished()
    }

    /// Open while the drawing screen is. Going back without sending moves on.
    private var drawingPresented: Binding<Bool> {
        Binding(
            get: { model.drawingViewModel != nil },
            set: { isPresented in
                if !isPresented {
                    model.drawingClosed()
                }
            }
        )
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
