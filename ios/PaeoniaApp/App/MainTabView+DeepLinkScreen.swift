import SwiftUI

/// What a notification tap clears before it opens its destination.
extension MainTabView {
    /// Clears what would hide where the link goes. False when a newer link arrived while
    /// a sheet was leaving.
    func clearScreen(for deepLink: PaeoniaDeepLink) async -> Bool {
        // The couple chat over the tabs would hide where any other link goes.
        isCoupleChatSlidOver = isCoupleChatSlidOver && deepLink == .coupleChat
        // RootView opens these over everything itself.
        guard deepLink != .subscription, deepLink != .dataExport else {
            return true
        }
        var leaveBy = modalsLeaveBy
        // The sheet of a form the link waited for can still be on its way out too.
        if closeModals(hiding: deepLink) || UnsavedForms.shared.justClosed {
            leaveBy = ContinuousClock.now + .seconds(1)
            modalsLeaveBy = leaveBy
        }
        // A link that arrives while an earlier link's sheets are still leaving waits for them too.
        guard let leaveBy, ContinuousClock.now < leaveBy else {
            return true
        }
        await waitForModalsToLeave(by: leaveBy)
        return isCurrent(deepLink)
    }

    /// Closes the sheets and covers from this screen, keeping the one the link leads to.
    /// An answer or a letter being written stays in its draft. True when one closed.
    private func closeModals(hiding deepLink: PaeoniaDeepLink) -> Bool {
        var closed = models.mail.closeHidingPage()
        if isSearchPresented, !deepLink.isSearch {
            isSearchPresented = false
            closed = true
        }
        if deepLink != .streak, showStreakDetail || showStreakRestore || streakMilestone != nil {
            showStreakDetail = false
            showStreakRestore = false
            streakMilestone = nil
            closed = true
        }
        // Closed without its buttons, so it comes back on Us.
        if unusedStreakPayment != nil {
            unusedStreakPayment = nil
            closed = true
        }
        if isAnswerFlowPresented, !deepLink.opensTodaysQuestion {
            isAnswerFlowPresented = false
            closed = true
        }
        if partnerAnswerQuestion != nil {
            partnerAnswerQuestion = nil
            closed = true
        }
        if models.topicRounds.isPresenting, !deepLink.isTopicRound {
            models.topicRounds.close()
            closed = true
        }
        if isLookBackDrawingHistoryPresented {
            isLookBackDrawingHistoryPresented = false
            closed = true
        }
        if isPartnerStatusPresented {
            isPartnerStatusPresented = false
            closed = true
        }
        // The camera keeps the picture and what was chosen for it, and a send under way goes on.
        if let sendTo = cameraTabModel.sendTo, deepLink != .camera {
            sendTo.editor.interruptedChoice = sendTo.destination.choice
            cameraTabModel.sendTo = nil
            closed = true
        }
        if models.recap.presented != nil, !deepLink.isRecap {
            models.recap.presented = nil
            closed = true
        }
        return closed
    }

    /// SwiftUI can't present a sheet while another is still leaving, so a link that opens
    /// one waits until the screen is clear. A sheet RootView keeps up ends the wait after a second.
    private func waitForModalsToLeave(by deadline: ContinuousClock.Instant) async {
        while PaeoniaAppWindow.isCovered, ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
}

private extension PaeoniaDeepLink {
    var isSearch: Bool {
        if case .search = self { true } else { false }
    }

    /// Opens the round picker or moves the round screen, so those stay up.
    var isTopicRound: Bool {
        switch self {
        case .topicRoundPicker, .topicRound: true
        default: false
        }
    }

    var isRecap: Bool {
        if case .recap = self { true } else { false }
    }
}
