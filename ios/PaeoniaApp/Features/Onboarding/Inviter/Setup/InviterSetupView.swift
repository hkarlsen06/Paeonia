import SwiftUI

/// The steps before the paywall for a new account without a partner, between profile
/// setup and the paywall. Each step crossfades into the next. `InviterSetupModel`
/// decides them. The drawing step's canvas is not here. It fills the screen, so the root
/// puts it over the frame (`InviterSetupDrawingStage`).
struct InviterSetupView: View {
    let model: InviterSetupModel
    let welcomeFlow: WelcomeFlowModel
    let ownerUserID: String
    let authorName: String?
    /// The first question's model. Nil builds the real one.
    let firstDay: InviterFirstDayModel?

    var body: some View {
        ZStack {
            switch model.screen {
            case .drawing:
                EmptyView()
            case let .sentDrawing(sent):
                SentDrawingStep(
                    sent: sent,
                    purpose: .waitsForPartner,
                    arrival: model.flight.arrival,
                    authorName: authorName,
                    onLandedContinue: { Task { await model.landedContinued() } },
                    onFinish: { Task { await model.widgetNudgeFinished() } }
                )
                .transition(.opacity)
            case .question:
                if let firstDay = model.firstDay {
                    InviterSetupQuestionStep(model: firstDay) {
                        Task { await model.questionAnswered() }
                    }
                    .transition(.opacity)
                }
            case nil:
                ProgressView()
                    .tint(.paeoniaAccentPrimary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
            }
        }
        // The drawing screen holds while the landed drawing goes in under it.
        .animation(model.flight.coversSteps ? nil : PaeoniaMotion.meaningfulMoment, value: model.screen)
        .analyticsScreen("inviter_setup")
        .task(id: ownerUserID) {
            await model.start(
                ownerUserID: ownerUserID,
                authorName: authorName,
                firstDay: firstDay ?? InviterFirstDayModel(
                    ownerUserID: UUID(uuidString: ownerUserID),
                    authorName: authorName
                ),
                welcomeFlow: welcomeFlow
            )
        }
    }
}

/// The drawing step's canvas over `frame`, which is the root's `PaeoniaScreenFrame`. The
/// canvas fills the screen, so it sits over the frame and its progress bar instead of in
/// it, and the sent drawing flies from it into the Home Screen picture of
/// `SentDrawingStep` in the frame. `isActive` false closes the canvas, for when the frame
/// shows another screen. The frame stays one view from profile setup to the paywall, so
/// its progress bar animates between them.
struct InviterSetupDrawingStage<Frame: View>: View {
    let model: InviterSetupModel
    var isActive = true
    @ViewBuilder let frame: () -> Frame

    var body: some View {
        DrawingFlightStage(flight: model.flight, isCanvasOpen: isCanvasOpen) {
            frame()
        } canvas: { _ in
            if let drawingViewModel = model.drawingViewModel {
                FirstDrawingCanvas(
                    drawingViewModel: drawingViewModel,
                    purpose: .waitsForPartner,
                    flight: model.flight,
                    onBack: nil,
                    onSent: { picture in Task { await model.drawingSent(picture) } }
                )
            }
        }
        .animation(PaeoniaMotion.meaningfulMoment, value: isCanvasOpen)
    }

    private var isCanvasOpen: Bool {
        isActive && model.isCanvasOpen
    }
}

/// The first question before the paywall. It shows the question, and Answer opens the
/// answer flow as a full-screen cover that zooms out of the question's card, as Home
/// opens today's question. Reduce Motion keeps the cover's own transition. Once the
/// answer is saved and the flow closes, the step is over. It has no Later: the answer
/// is the gift the partner unwraps, and it takes a moment. Closing the flow comes back
/// here.
struct InviterSetupQuestionStep: View {
    let model: InviterFirstDayModel
    let onFinish: () -> Void

    @State private var questionsModel: FirstDayQuestionsModel?
    /// The question the flow closed with, applied once the cover is gone.
    @State private var closedQuestion: FirstDayQuestion?
    @State private var isOpeningQuestions = false
    @State private var hasFinished = false
    @Namespace private var questionZoom
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        OnboardingStepScaffold(
            title: .inviterSetupQuestionTitle,
            message: .inviterSetupQuestionMessage,
            primary: isAnswered
                ? OnboardingStepAction(title: .inviterSetupQuestionAnsweredButton, isEnabled: false) {}
                : OnboardingStepAction(title: .inviterSetupQuestionAnswerButton, isLoading: isOpeningQuestions) {
                    openQuestions()
                },
            isReady: model.hasLoaded
        ) {
            if let question = model.draft?.question {
                DailyQuestionCard(prompt: question.prompt(for: .current)) {
                    EmptyView()
                } footer: {
                    Label {
                        Text(.firstDayQuestionsRevealRule)
                    } icon: {
                        Image(systemName: "lock.fill")
                            .accessibilityHidden(true)
                    }
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .zoomSource(Self.zoomID, in: reduceMotion ? nil : questionZoom, cornerRadius: PaeoniaRadius.standard)
            }
        }
        .accessibilityIdentifier("inviter.setup.question")
        .onChange(of: model.loadFailure) { _, failure in
            guard let failure else {
                return
            }
            bannerCenter.show(.error(
                title: String(localized: .inviterQuestionsLoadFailedTitle),
                message: String(
                    localized: failure == .offline
                        ? .inviterQuestionsLoadFailedOfflineMessage
                        : .commonActionFailedMessage
                )
            ))
            model.clearLoadFailure()
        }
        .fullScreenCover(item: $questionsModel, onDismiss: questionsClosed) { questionsModel in
            FirstDayQuestionsFlow(model: questionsModel) { question in
                closedQuestion = question
                self.questionsModel = nil
            }
            .zoomTransition(Self.zoomID, in: questionZoom, enabled: !reduceMotion)
            .environment(bannerCenter)
            .paeoniaBanner(bannerCenter)
        }
    }

    private static let zoomID = "inviterSetup.question"

    /// The flow closed with an answer, so the step only waits to move on. The step shows
    /// again while the flow zooms back into the card, before the next step comes in.
    private var isAnswered: Bool {
        hasFinished || closedQuestion?.answerText != nil
    }

    private func openQuestions() {
        guard !isOpeningQuestions else {
            return
        }
        isOpeningQuestions = true
        Task {
            questionsModel = await model.makeQuestionsModel()
            isOpeningQuestions = false
        }
    }

    private func questionsClosed() {
        guard let closedQuestion else {
            return
        }
        self.closedQuestion = nil
        model.questionsFlowClosed(with: closedQuestion)
        if model.hasAnsweredQuestion {
            finish()
        }
    }

    private func finish() {
        guard !hasFinished else {
            return
        }
        hasFinished = true
        onFinish()
    }
}
