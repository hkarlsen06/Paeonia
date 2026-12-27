import SwiftUI

/// The couple's flower opens once for each of the two, when that person has read both answers to a
/// question for the first time. It comes when they are back on Us or Chats and nothing is over the
/// screen.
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
                isCovered: isCoveredByOtherScreens,
                bloom: { actions.answeredFirstQuestionTogether(firstFlowerClosesFirstDay) }
            )
        }
    }

    /// Something is over the front tab, or a chat, the drawing or the You page is open in it.
    var isFrontTabCovered: Bool {
        rootCoversHome || isBehindCelebration || isModalOpen || models.mail.presentation != nil
            || firstDayQuestionOpenedAt != nil || visibleChatSubject != nil || widgetDrawingPresented.wrappedValue
            || models.youPage.isOpen && selection.wrappedValue == .us
    }

    /// By a sheet that a screen opened itself, or by a call.
    func isCoveredByOtherScreens() -> Bool {
        PaeoniaAppWindow.isCovered || callCenter?.isInCall == true || callCenter?.isOverlayShowingCall == true
    }

    var isRestingOnUsOrChats: Bool {
        guard scenePhase == .active, launchIntroComplete, !AppLockModel.shared.isCovering, !isFrontTabCovered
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
    /// By a sheet that a screen opened itself, or by a call.
    let isCovered: () -> Bool
    let bloom: () -> Void

    var body: some View {
        let isDue = isInFront && dailyChallenge.firstFlower == .due
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: isDue) {
                guard isDue else { return }
                // It stays awaited until it is on the screen, so one that something got in the way of
                // is asked for again.
                while isAwaited() {
                    // The chat slides away and the person's hands are still first.
                    let interaction = AppInteraction.generation
                    try? await Task.sleep(for: delay)
                    guard !Task.isCancelled else { return }
                    if interaction == AppInteraction.generation, !isCovered(), isAwaited() { bloom() }
                }
            }
    }
}
