import SwiftUI

/// The question's chat over Us, opened from the question card.
extension MainTabView {
    func answeringFromUs(on content: some View) -> some View {
        content.modifier(DailyReplyPresenter(model: models.dailyReply, bannerCenter: bannerCenter))
    }
}

private struct DailyReplyPresenter: ViewModifier {
    let model: DailyReplyModel
    let bannerCenter: PaeoniaBannerCenter

    func body(content: Content) -> some View {
        content
            .environment(model)
            .sheet(item: openChat) { open in
                DailyReplySheet(question: open.question, model: model)
                    .environment(bannerCenter)
                    .paeoniaBanner(bannerCenter)
            }
    }

    private var openChat: Binding<DailyReplyModel.OpenChat?> {
        Binding(
            get: { model.openChat },
            set: { if $0 == nil { model.close() } }
        )
    }
}

/// The question's page as it is in Chats, with a close button that goes back to Us.
private struct DailyReplySheet: View {
    let question: DailyChallengeQuestion
    let model: DailyReplyModel
    @Environment(\.threadChatContext) private var chatContext

    var body: some View {
        NavigationStack {
            DailyQuestionChatPage(
                question: question,
                viewModel: model.dailyChallenge,
                privacySafetyService: chatContext.reporting.service,
                privacyOperationProvider: chatContext.reporting.operationProvider,
                onReportedAndLeft: chatContext.reporting.onReportedAndLeft
            )
            .environment(\.threadChatUsesPartialHeight, true)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    PaeoniaToolbarClose { model.close() }
                        .accessibilityIdentifier("daily.chat.close")
                }
            }
        }
    }
}
