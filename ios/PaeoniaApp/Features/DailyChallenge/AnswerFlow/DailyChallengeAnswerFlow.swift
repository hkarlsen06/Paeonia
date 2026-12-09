import SwiftUI

/// Answers one daily question. When the partner has already answered, it then opens
/// the conversation in the same cover. Otherwise it closes, and the daily card shows
/// that the answer is on its way. An answered question opened later still opens its
/// conversation.
///
/// With `requiresAnswer`, as for the first day's question, the flow has no Close and no
/// swipe to close until an answer is sent. A question that can't load still closes, so
/// nobody is stuck on an error.
struct DailyChallengeAnswerFlow: View {
    let viewModel: DailyChallengeViewModel
    var questionID: UUID?
    var requiresAnswer = false
    var onClose: () -> Void = {}
    var privacySafetyService: (any PrivacySafetyServicing)?
    var privacyOperationProvider: (any SyncClientOperationProviding)?
    var onReportedAndLeft: () -> Void = {}

    @Environment(PaeoniaBannerCenter.self) var bannerCenter
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State var committedAnswerHold: DailyAnswerStepVisualHold?
    @State var heldQuestion: DailyChallengeQuestion?
    @State var chat: ThreadChatViewModel?
    @State var sentQuestionID: UUID?
    @State var submittedAnswer: DailySendingPreview?
    @FocusState var isComposerFocused: Bool

    enum Phase {
        case loading
        case answering
        case unavailable
    }

    var currentQuestion: DailyChallengeQuestion? {
        if let questionID { return viewModel.knownQuestion(questionID) }
        return viewModel.snapshot.todayQuestion
    }

    var phase: Phase {
        if heldQuestion != nil || currentQuestion != nil { return .answering }
        // Like Home's card, it doesn't say there is no question before the first load settles.
        if viewModel.isStarting || viewModel.isLoading || !viewModel.hasResolvedTodayState { return .loading }
        return .unavailable
    }

    var canClose: Bool {
        !requiresAnswer || sentQuestionID != nil || phase == .unavailable
    }

    var body: some View {
        Group {
            if let chat {
                DailyAnswerFlowChat(
                    chat: chat,
                    viewModel: viewModel,
                    submittedAnswer: submittedAnswer,
                    privacySafetyService: privacySafetyService,
                    privacyOperationProvider: privacyOperationProvider,
                    onReportedAndLeft: onReportedAndLeft,
                    onClose: dismiss,
                    waitingContent: { answeringPresentation }
                )
                .transition(.opacity)
            } else {
                answeringPresentation
            }
        }
        .task(id: currentQuestion?.id) {
            guard let question = currentQuestion,
                  question.hasOwnAnswer || viewModel.isSending(question.id)
            else { return }
            await openChat(for: question)
        }
        .onChange(of: wasAnswerReturned) { _, returned in
            guard returned else { return }
            withAnimation(PaeoniaMotion.stateChange) {
                chat = nil
                heldQuestion = nil
                committedAnswerHold = nil
            }
        }
        .onChange(of: viewModel.notice) { _, notice in showBanner(for: notice) }
        .onChange(of: currentQuestion?.id) { previousID, _ in announcePartnerSkip(of: previousID) }
    }

    private var answeringPresentation: some View {
        phaseContent
            .paeoniaReadableWidth()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { PaeoniaGlowBackground() }
            .closesOnSwipeRight(isEnabled: canClose, perform: dismiss)
    }
}

#if DEBUG
#Preview {
    DailyChallengeAnswerFlowPreviewHost()
}

private struct DailyChallengeAnswerFlowPreviewHost: View {
    @State private var viewModel = DailyChallengeViewModel(service: PreviewDailyChallengeService())

    var body: some View {
        DailyChallengeAnswerFlow(viewModel: viewModel)
            .environment(PaeoniaBannerCenter())
            .preferredColorScheme(.dark)
            .task {
                await viewModel.configure(currentUserID: PreviewDailyChallengeService.userID)
            }
    }
}
#endif
