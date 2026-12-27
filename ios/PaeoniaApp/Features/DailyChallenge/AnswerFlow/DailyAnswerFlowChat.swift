import SwiftUI

/// An answer flow's cover: the answer screen, and once the user has sent their answer, the
/// question's chat, with both answers, the partner's lit up, and the composer. The chat
/// has its own navigation stack, a close button and the report screen. The daily flow
/// (`DailyChallengeAnswerFlow`) and the topic flow (`DailyPartnerAnswerFlow`) both end
/// here, so closing returns the user to the screen that opened the flow.
///
/// When the partner has already answered, the answer screen stays up until the chat can
/// open straight on the reveal: both answers in and their photos in memory. It then
/// fades into the chat while the question and the user's answer move into their bubbles
/// (`DailyRevealMorph`), so the page never shifts as the partner's answer lands. A slow
/// upload still opens the waiting page, which shows the user's answer until the reply
/// unlocks. The answer screen is one view from the first letter to the chat. A second copy
/// would leave the first at the keyboard's height, with black below it, while the chat is
/// built. After the couple's day ends, today's snapshot can drop the exchange, so the
/// chat keeps its own copy of the question instead of going back to the unanswered one.
struct DailyAnswerFlowChat<AnswerScreen: View>: View {
    /// Nil while the answer is being written and until its chat is ready.
    let chat: ThreadChatViewModel?
    let viewModel: DailyChallengeViewModel
    var submittedAnswer: DailySendingPreview?
    var privacySafetyService: (any PrivacySafetyServicing)?
    var privacyOperationProvider: (any SyncClientOperationProviding)?
    var onReportedAndLeft: () -> Void = {}
    let onClose: () -> Void
    /// Moves on to the topic's next question. Nil for a daily question.
    var onNext: (() -> Void)?

    @ViewBuilder var answerScreen: () -> AnswerScreen

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var didWaitForReveal = false
    @State private var preloadedPhotos: [RevealedPhoto] = []
    @State private var morph = DailyRevealMorph()
    @State private var reportTarget: PrivacyReportTarget?

    private enum Stage {
        case answerScreen
        /// Both screens are up while the answer screen's parts move into the chat.
        case morphing
        case chat
    }

    /// The live copy of the chat's question, carrying the partner's reply once it unlocks.
    private var question: DailyChallengeQuestion? {
        chat?.question.map { viewModel.latestQuestion($0) }
    }

    var body: some View {
        // The fade carries its own timing, so the chat's first layout doesn't animate. The answer
        // screen fades out over a chat already in full. The chat's layers fade one by one, so
        // the black behind its page would darken the screen if it faded in.
        ZStack {
            if let chat, stage != .answerScreen {
                conversation(chat)
                    .environment(\.dailyRevealMorph, isMorphRunning ? .init(morph: morph, side: .chat) : nil)
                    .opacity(stage == .morphing && morph.phase < .moving ? 0 : 1)
                    .transition(.asymmetric(
                        insertion: .identity,
                        removal: .opacity.animation(PaeoniaMotion.loadingReveal)
                    ))
            }
            if stage != .chat {
                answerScreen()
                    .environment(\.dailyRevealMorph, .init(morph: morph, side: .answerScreen))
                    .animation(morph.phase == .moving ? DailyRevealMorph.animation : nil) { content in
                        content.opacity(morph.phase >= .moving ? 0 : 1)
                    }
                    .transition(.opacity.animation(PaeoniaMotion.loadingReveal))
                    .zIndex(1)
            }
        }
        .task(id: stage == .morphing) {
            guard stage == .morphing, morph.phase == .measuring else { return }
            await morph.play()
        }
        .onChange(of: question, initial: true) { _, question in
            if let question { chat?.refreshQuestion(question) }
        }
        // A refused answer goes back to the answer screen, and sending it again reveals afresh.
        .onChange(of: chat == nil) { _, isGone in
            guard isGone else { return }
            morph = DailyRevealMorph()
            didWaitForReveal = false
        }
        .task(id: partnerHasAnswered) {
            guard let partnerHasAnswered else { return }
            // Keep the filled composer briefly while a quick answer uploads and unlocks
            // the partner's reply. On a slow connection, open the waiting conversation
            // after 2 seconds instead of leaving the Send spinner frozen.
            do {
                try await Task.sleep(for: partnerHasAnswered ? .seconds(2) : .milliseconds(600))
                didWaitForReveal = true
            } catch { }
        }
        .task(id: revealedPhotos) {
            let photos = revealedPhotos
            await withTaskGroup(of: Void.self) { group in
                for photo in photos {
                    group.addTask { [id = photo.id, context = photo.context] in
                        guard !Task.isCancelled else { return }
                        await DailyAnswerImageView.preload(id, context: context)
                    }
                }
            }
            guard !Task.isCancelled else { return }
            preloadedPhotos = photos
        }
    }

    private var stage: Stage {
        guard let chat else { return .answerScreen }
        if morph.hasLanded { return .chat }
        // Once the parts are placed the morph runs to the end.
        if morph.phase > .measuring { return .morphing }
        if chat.revealsPartnerAnswer, !didWaitForReveal, !isReadyToReveal(chat) { return .answerScreen }
        return chat.revealsPartnerAnswer && !didWaitForReveal && !reduceMotion ? .morphing : .chat
    }

    private var isMorphRunning: Bool {
        stage == .morphing || morph.hasLanded
    }

    /// Nil until there is a chat to wait for.
    private var partnerHasAnswered: Bool? {
        chat == nil ? nil : question?.hasPartnerAnswer == true
    }

    /// The chat can open on the reveal with nothing left to load in after it shows.
    private func isReadyToReveal(_ chat: ThreadChatViewModel) -> Bool {
        chat.isChatAvailable && preloadedPhotos == revealedPhotos
    }

    private nonisolated struct RevealedPhoto: Equatable, Sendable {
        let id: UUID
        let context: MediaReadContext
    }

    /// Both answers' photos in the round the chat opens on, once the partner's can be seen.
    private var revealedPhotos: [RevealedPhoto] {
        guard let chat, let round = chat.rounds.first(where: { $0.id == chat.question?.id }),
              round.mediaAnswerKind == .photo,
              let partnerAnswer = round.partnerAnswerDetail, partnerAnswer.canViewAnswer
        else { return [] }
        return [round.ownAnswerDetail, partnerAnswer].compactMap { answer in
            guard let answer, answer.canViewAnswer, let id = answer.mediaAssetIDs.first else { return nil }
            return RevealedPhoto(id: id, context: answer.photoContext)
        }
    }

    private func conversation(_ chat: ThreadChatViewModel) -> some View {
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
