import SwiftUI

/// The question's chat inside an answer flow's cover, once the user has sent their
/// answer: the question, both answers with the partner's lit up, and the composer. It
/// has its own navigation stack, a close button and the report screen. The daily flow
/// (`DailyChallengeAnswerFlow`) and the topic flow (`DailyPartnerAnswerFlow`) both end
/// here, so closing returns the user to the screen that opened the flow.
///
/// Open the conversation at once. If both answers are already available,
/// their text can move into the chat while the conversation becomes interactive.
struct DailyAnswerFlowChat<WaitingContent: View>: View {
    let chat: ThreadChatViewModel
    let viewModel: DailyChallengeViewModel
    var submittedAnswer: DailySendingPreview?
    var privacySafetyService: (any PrivacySafetyServicing)?
    var privacyOperationProvider: (any SyncClientOperationProviding)?
    var onReportedAndLeft: () -> Void = {}
    let onClose: () -> Void
    /// Moves on to the topic's next question. Nil for a daily question.
    var onNext: (() -> Void)?

    @ViewBuilder var waitingContent: () -> WaitingContent

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var enteredChat = false
    @State private var morph = DailyRevealMorph()
    @State private var reportTarget: PrivacyReportTarget?

    /// The live copy of the chat's question, carrying the partner's reply once it unlocks.
    private var question: DailyChallengeQuestion? {
        chat.question.map { viewModel.latestQuestion($0) }
    }

    var body: some View {
        ZStack {
            conversation
                .environment(\.dailyRevealMorph, morphing || morph.hasLanded ? .init(morph: morph, side: .chat) : nil)
                .animation(morph.phase == .moving ? DailyRevealMorph.animation : nil) { content in
                    content.opacity(morphing && morph.phase < .moving ? 0 : 1)
                }
                .allowsHitTesting(!morphing || morph.phase >= .moving)
            if morphing {
                waitingContent()
                    .environment(\.dailyRevealMorph, .init(morph: morph, side: .answerScreen))
                    .animation(morph.phase == .moving ? DailyRevealMorph.animation : nil) { content in
                        content.opacity(morph.phase >= .moving ? 0 : 1)
                    }
                    .allowsHitTesting(morph.phase < .moving)
            }
        }
        .task(id: morphing) {
            if morphing {
                await morph.play()
            } else {
                enteredChat = true
            }
        }
        .onChange(of: question, initial: true) { _, question in
            if let question { chat.refreshQuestion(question) }
        }
    }

    private var morphing: Bool {
        guard !enteredChat, !morph.hasLanded, !reduceMotion else { return false }
        if morph.phase > .measuring { return true }
        return chat.revealsPartnerAnswer && chat.isChatAvailable && question?.mediaAnswerKind != .photo
    }

    private var conversation: some View {
        NavigationStack {
            ThreadChatView(
                viewModel: chat,
                question: question,
                participants: viewModel.participants,
                onReport: { reportTarget = $0 },
                sendingAnswer: question.flatMap { viewModel.sendingPreview(for: $0) } ?? submittedAnswer,
                onClose: onClose
            )
            .analyticsScreen("daily_chat")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    PaeoniaToolbarClose(action: onClose)
                        .accessibilityIdentifier("daily.chat.close")
                }
            }
            .modifier(TopicNextQuestionActions(onNext: onNext, isChatAvailable: chat.isChatAvailable))
            .navigationDestination(item: $reportTarget, destination: reportScreen)
        }
    }

    @ViewBuilder
    private func reportScreen(_ reportTarget: PrivacyReportTarget) -> some View {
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

/// A topic question's page moves on to the topic's next question: a button at the
/// bottom while the waiting page shows (it has no composer), and Next in the toolbar
/// once the chat is open. Nothing for a daily question.
private struct TopicNextQuestionActions: ViewModifier {
    let onNext: (() -> Void)?
    let isChatAvailable: Bool

    func body(content: Content) -> some View {
        content
            .toolbar {
                if let onNext, isChatAvailable {
                    ToolbarItem(placement: .confirmationAction) {
                        PaeoniaToolbarConfirmation(.topicsFlowNext, action: onNext)
                        .accessibilityIdentifier("topics.flow.next")
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let onNext, !isChatAvailable {
                    Button(action: onNext) {
                        Text(.topicsFlowNextQuestion)
                    }
                    .buttonStyle(PaeoniaPrimaryButtonStyle())
                    .contentMargins(for: .container, edges: .horizontal)
                    .padding(.bottom, PaeoniaSpacing.space8)
                    .paeoniaReadableWidth()
                    .paeoniaBannerBottomEdge()
                    .accessibilityIdentifier("topics.flow.nextQuestion")
                }
            }
    }
}
