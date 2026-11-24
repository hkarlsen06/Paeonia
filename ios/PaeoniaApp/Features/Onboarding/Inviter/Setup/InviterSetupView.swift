import SwiftUI

/// The steps before the paywall for the person who starts the couple, in the screen
/// frame between profile setup and the paywall. Each step crossfades into the next.
/// `InviterSetupModel` decides them.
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
            case .widget:
                if let drawing = model.drawing {
                    WidgetNudgeStep(drawing: drawing, authorName: authorName) { _ in
                        model.widgetFinished()
                    }
                    .transition(.opacity)
                }
            case .question:
                if let firstDay = model.firstDay {
                    InviterSetupQuestionStep(model: firstDay, onFinish: model.questionFinished)
                        .transition(.opacity)
                }
            case nil:
                ProgressView()
                    .tint(.paeoniaAccentPrimary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
            }
        }
        .animation(PaeoniaMotion.meaningfulMoment, value: model.screen)
        .analyticsScreen("inviter_setup")
        .task(id: ownerUserID) {
            await model.start(
                ownerUserID: ownerUserID,
                firstDay: firstDay ?? InviterFirstDayModel(
                    ownerUserID: UUID(uuidString: ownerUserID),
                    authorName: authorName
                ),
                welcomeFlow: welcomeFlow
            )
        }
    }
}

/// The first question before the paywall. It shows the question, and Answer opens the
/// answer flow as a full-screen cover, as the invite screen does. Once the answer is
/// saved and the flow closes, the step is over. Later skips it, and the invite screen
/// still offers the question.
struct InviterSetupQuestionStep: View {
    let model: InviterFirstDayModel
    let onFinish: () -> Void

    @State private var questionsModel: FirstDayQuestionsModel?
    /// The question the flow closed with, applied once the cover is gone.
    @State private var closedQuestion: FirstDayQuestion?
    @State private var isOpeningQuestions = false
    @State private var hasFinished = false
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter

    var body: some View {
        OnboardingStepScaffold(
            title: .inviterSetupQuestionTitle,
            message: .inviterSetupQuestionMessage,
            primary: OnboardingStepAction(title: .inviterSetupQuestionAnswerButton, isLoading: isOpeningQuestions) {
                openQuestions()
            },
            secondary: OnboardingStepAction(title: .inviterSetupQuestionLaterButton) {
                finish()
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
            .environment(bannerCenter)
            .paeoniaBanner(bannerCenter)
        }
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
