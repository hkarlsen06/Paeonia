import SwiftUI

/// What the person has in front of them, which the notification router reads to hold back a notice
/// about something already on screen. A notice already showing leaves when its screen opens.
extension MainTabView {
    var foregroundScreen: ForegroundScreen {
        if let visibleChatSubject { return .chat(visibleChatSubject) }
        if isAnswerFlowPresented {
            let today = dailyChallengeViewModel.snapshot.todayQuestion
            return .answering(instanceID: today?.id, coupleDayID: today?.coupleDayID)
        }
        if let partnerAnswerQuestion {
            return .answering(instanceID: partnerAnswerQuestion.id, coupleDayID: partnerAnswerQuestion.coupleDayID)
        }
        // The round turns the partner's answers over as they come, so "new answers" would only interrupt it.
        if models.topicRounds.isPresenting { return .topics }
        guard !isModalOpen else { return .elsewhere }
        switch selection.wrappedValue {
        case .us where widgetDrawingPresented.wrappedValue:
            return .widgetDrawing
        case .us where isWidgetPhotoPresented:
            return .widgetPhoto
        case .questions where !widgetDrawingPresented.wrappedValue:
            return questionsPath.isEmpty ? .questions : .topics
        case .games:
            return openGameKind.map(ForegroundScreen.game) ?? .elsewhere
        default:
            return .elsewhere
        }
    }

    func tellingRouterTheScreen(on content: some View) -> some View {
        content
            .onChange(of: foregroundScreen, initial: true) { _, screen in
                PaeoniaNotificationRouter.shared.screen = screen
                bannerCenter.dismiss(shownLiveOn: screen)
            }
            .onDisappear { PaeoniaNotificationRouter.shared.screen = .elsewhere }
    }
}
