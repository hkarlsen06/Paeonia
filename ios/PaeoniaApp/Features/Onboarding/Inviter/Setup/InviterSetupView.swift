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
    let joinCodeSubmission: PairingCodeSubmission

    @State private var isRestoring = false
    @State private var restoreFailed = false

    var body: some View {
        if welcomeFlow.interruptedByInvite {
            OnboardingStepScaffold(
                title: .welcomeResumeTitle,
                message: restoreFailed ? .welcomeResumeFailure : .welcomeResumeMessage,
                primary: OnboardingStepAction(
                    title: .welcomeResumeRestore, isLoading: isRestoring, action: restoreSetup
                ),
                secondary: OnboardingStepAction(
                    title: .welcomeResumeDiscard, isEnabled: !isRestoring, action: welcomeFlow.discardInterruptedSetup
                )
            ) {
                EmptyView()
            }
        } else {
            setup
        }
    }

    private func restoreSetup() {
        guard !isRestoring else { return }
        isRestoring = true
        Task {
            defer { isRestoring = false }
            do {
                try await welcomeFlow.restoreInterruptedSetup(ownerUserID: ownerUserID)
            } catch {
                restoreFailed = true
            }
        }
    }

    private var setup: some View {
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
                    InviterSetupQuestionStep(model: firstDay, joinCodeSubmission: joinCodeSubmission) {
                        Task { await model.questionStepFinished() }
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
/// answer is saved and the flow closes, the step is over. The inviter can also answer
/// later on the invite screen or use their partner's code to join instead.
struct InviterSetupQuestionStep: View {
    let model: InviterFirstDayModel
    let joinCodeSubmission: PairingCodeSubmission
    let onFinish: () -> Void

    @State private var questionsModel: FirstDayQuestionsModel?
    /// The question the flow closed with, applied once the cover is gone.
    @State private var closedQuestion: FirstDayQuestion?
    @State private var isOpeningQuestions = false
    @State private var hasFinished = false
    @State private var isEnteringCode = false
    @Namespace private var questionZoom
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let failure = model.loadFailure {
                failedQuestion(failure)
            } else {
                question
            }
        }
        .sheet(isPresented: $isEnteringCode) {
            PairingCodeEntrySheet(
                title: .pairingCodeEntryTitle,
                message: .paywallInviteSheetMessage,
                submitTitle: .pairingCodeEntrySubmit,
                submission: joinCodeSubmission
            )
        }
        .onChange(of: model.hasAnsweredQuestion, initial: true) { _, answered in
            if answered, questionsModel == nil { finish() }
        }
    }

    private var question: some View {
        OnboardingStepScaffold(
            title: .inviterSetupQuestionTitle,
            message: .inviterSetupQuestionMessage,
            primary: primaryAction,
            secondary: laterAction
        ) {
            if !model.hasLoaded {
                ProgressView().tint(.paeoniaAccentPrimary)
            }
            if let question = model.draft?.question {
                DailyQuestionCard(
                    prompt: question.prompt(for: .current), cornerRadius: PaeoniaRadius.standard
                ) {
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
            if !isAnswered { joinButton }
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

    private func failedQuestion(_ failure: PaeoniaFailure) -> some View {
        PaeoniaScreenScroll {
            PaeoniaLoadFailureView(
                failure: failure,
                offlineTitle: .inviterQuestionsLoadFailedTitle,
                offlineMessage: .inviterQuestionsLoadFailedOfflineMessage,
                failedMessage: .commonActionFailedMessage
            ) {
                VStack(spacing: PaeoniaSpacing.space8) {
                    Button(action: retry) { Text(.commonTryAgain) }
                        .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: isOpeningQuestions))
                        .disabled(isOpeningQuestions)
                    Button(action: finish) { Text(.inviterSetupQuestionLater) }
                        .buttonStyle(PaeoniaQuietButtonStyle())
                        .accessibilityIdentifier("inviter.setup.question.later")
                    joinButton
                }
            }
        }
    }

    private var joinButton: some View {
        Button { isEnteringCode = true } label: { Text(.pairingInviteJoinButton) }
            .buttonStyle(PaeoniaQuietButtonStyle())
            .accessibilityIdentifier("inviter.setup.question.join")
    }

    private func retry() {
        isOpeningQuestions = true
        Task {
            await model.loadQuestion()
            isOpeningQuestions = false
        }
    }

    private var primaryAction: OnboardingStepAction? {
        guard model.hasLoaded else { return nil }
        if isAnswered {
            return OnboardingStepAction(title: .inviterSetupQuestionAnsweredButton, isEnabled: false) {}
        }
        return OnboardingStepAction(
            title: .inviterSetupQuestionAnswerButton, isLoading: isOpeningQuestions, action: openQuestions
        )
    }

    private var laterAction: OnboardingStepAction? {
        guard !isAnswered else { return nil }
        return OnboardingStepAction(
            title: .inviterSetupQuestionLater, identifier: "inviter.setup.question.later", action: finish
        )
    }

    private static let zoomID = "inviterSetup.question"

    /// The flow closed with an answer, so the step only waits to move on. The step shows
    /// again while the flow zooms back into the card, before the next step comes in.
    private var isAnswered: Bool {
        model.hasAnsweredQuestion || closedQuestion?.answerText != nil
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
