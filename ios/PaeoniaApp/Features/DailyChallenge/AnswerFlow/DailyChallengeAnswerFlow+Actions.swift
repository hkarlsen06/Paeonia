import SwiftUI

extension DailyChallengeAnswerFlow {
    func dismiss() {
        isComposerFocused = false
        onClose()
    }

    func submitCurrent() async {
        guard let question = currentQuestion,
              viewModel.submittingQuestionID == nil,
              committedAnswerHold == nil
        else { return }

        heldQuestion = question
        committedAnswerHold = DailyAnswerStepVisualHold(question: question, viewModel: viewModel)
        await viewModel.submitAnswer(for: question)

        let didAnswer = viewModel.knownQuestion(question.id)?.hasOwnAnswer == true
            || viewModel.isSending(question.id)
        guard didAnswer else {
            heldQuestion = nil
            committedAnswerHold = nil
            return
        }

        PaeoniaHaptics.answerSent()
        submittedAnswer = viewModel.sendingPreview(for: question)
        sentQuestionID = question.id
        // Until the partner answers, the chat would only show the answer just written.
        // The flow closes instead. Us's seal moment or Chats' toast says it was sent.
        guard viewModel.latestQuestion(question).hasPartnerAnswer else {
            dismiss()
            return
        }
        await openChat(for: viewModel.latestQuestion(question), revealsPartnerAnswer: true)
    }

    /// Preparation reads only this phone. Uploads and the partner's reply can finish
    /// after the conversation opens.
    func openChat(for question: DailyChallengeQuestion, revealsPartnerAnswer: Bool = false) async {
        guard chat == nil else { return }
        isComposerFocused = false
        await viewModel.prepareChat(for: question)
        let prepared = viewModel.makeChatViewModel(question: question)
        if revealsPartnerAnswer { prepared.revealsPartnerAnswer = true }
        guard chat == nil else { return }
        withAnimation(PaeoniaMotion.stateChange) { chat = prepared }
    }

    func skipCurrent() async {
        guard let question = currentQuestion else { return }
        isComposerFocused = false
        await viewModel.shuffle(question)
    }

    /// Says so when today's question changed under the open screen because the partner
    /// skipped it. The server names the skipped question only for the partner who didn't
    /// skip, so a person's own skip shows nothing.
    func announcePartnerSkip(of previousID: UUID?) {
        guard let previousID, let question = currentQuestion,
              question.partnerSkippedInstanceID == previousID
        else { return }
        let partnerName = viewModel.participants.partnerName
        bannerCenter.showNews(
            .info(
                title: String(localized: .dailyChallengePartnerSkippedTitle(partnerName)),
                message: String(localized: .dailyChallengePartnerSkippedMessage),
                imageData: PaeoniaAppGroup.partnerAvatarData(),
                systemImage: "shuffle"
            )
        )
    }

    func showBanner(for notice: DailyChallengeViewModel.Notice?) {
        guard let notice else { return }
        bannerCenter.show(
            .error(
                title: String(localized: notice.title),
                message: String(localized: notice.message)
            )
        )
        viewModel.dismissNotice()
    }
}
