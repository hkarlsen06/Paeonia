import SwiftUI

/// The couple's flower opens once for each of the two, when that person has read both answers to a
/// question for the first time. Someone whose partner had answered before them gets it when the
/// answer flow closes (`offerNotificationsIfAnswered`). The other one gets it here, back on Us or
/// Chats after reading their partner's answer.
extension MainTabView {
    var awaitsFirstFlower: Bool {
        models.pairingCelebrationStore.awaitsFirstFlower(forCoupleID: identity.coupleID)
    }

    func followingFirstFlower(on content: some View) -> some View {
        content.background {
            FirstFlowerObserver(
                dailyChallenge: dailyChallengeViewModel,
                isInFront: isRestingOnUsOrChats,
                // The card on Us breaks the seal of a new answer first.
                delay: selection.wrappedValue == .us
                    ? DailyPromptCard.momentLength + .milliseconds(500) : .milliseconds(900),
                isAwaited: { awaitsFirstFlower },
                bloom: { actions.answeredFirstQuestionTogether(false) }
            )
        }
    }

    private var isRestingOnUsOrChats: Bool {
        guard scenePhase == .active, launchIntroComplete, !rootCoversHome, !isBehindCelebration,
              !AppLockModel.shared.isCovering, !isModalOpen, models.mail.presentation == nil,
              firstDayQuestionOpenedAt == nil, visibleChatSubject == nil, !widgetDrawingPresented.wrappedValue
        else { return false }
        return switch selection.wrappedValue {
        case .us: true
        case .questions: questionsPath.isEmpty && dailyChatQuestion == nil
        default: false
        }
    }
}

/// Reads the answers in its own scope, so a new one never runs `MainTabView.body`.
private struct FirstFlowerObserver: View {
    let dailyChallenge: DailyChallengeViewModel
    let isInFront: Bool
    let delay: Duration
    let isAwaited: () -> Bool
    let bloom: () -> Void

    var body: some View {
        let isDue = isInFront && dailyChallenge.hasReadBothAnswers
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: isDue) {
                guard isDue, isAwaited() else { return }
                // Until the chat has slid away and the person's hands are still.
                var interaction: Int
                repeat {
                    interaction = AppInteraction.generation
                    try? await Task.sleep(for: delay)
                    guard !Task.isCancelled else { return }
                } while interaction != AppInteraction.generation
                if isAwaited() { bloom() }
            }
    }
}
