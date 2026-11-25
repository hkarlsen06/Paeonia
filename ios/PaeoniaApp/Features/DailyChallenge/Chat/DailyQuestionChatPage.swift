import SwiftUI

/// A question's page with both answers and the chat, pushed from the Chats list or from a
/// theme. Reporting pushes the report screen over the chat, so going back returns to it.
struct DailyQuestionChatPage: View {
    let question: DailyChallengeQuestion
    let viewModel: DailyChallengeViewModel
    let privacySafetyService: (any PrivacySafetyServicing)?
    let privacyOperationProvider: (any SyncClientOperationProviding)?
    let onReportedAndLeft: () -> Void

    @State private var reportTarget: PrivacyReportTarget?

    var body: some View {
        ThreadChatView(
            viewModel: viewModel.makeChatViewModel(question: question),
            question: viewModel.latestQuestion(question),
            participants: viewModel.participants,
            onReport: { reportTarget = $0 },
            sendingAnswer: viewModel.sendingPreview(for: viewModel.latestQuestion(question))
        )
        .analyticsScreen("daily_chat")
        .navigationDestination(item: $reportTarget) { reportTarget in
            if let partnerUserID = viewModel.participants.partnerUserID {
                ReportAndLeaveView(
                    partnerUserID: partnerUserID,
                    partnerName: viewModel.participants.partnerName,
                    reportTarget: reportTarget,
                    service: privacySafetyService,
                    operationProvider: privacyOperationProvider,
                    onReportedAndLeft: onReportedAndLeft
                )
            }
        }
    }
}
