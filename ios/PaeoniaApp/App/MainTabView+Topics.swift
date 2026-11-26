import SwiftUI

/// Screens pushed on the Questions tab.
enum QuestionsDestination: Hashable {
    /// The Topics shelf.
    case topics
    /// One topic, by key.
    case topic(String)
    /// A topic question's chat, pushed over its topic so going back returns there.
    case questionChat(DailyChallengeQuestion)
}

/// The topics on the Questions tab: the shelf, a topic's screen, and the answer
/// session, which shares the daily answer cover (`partnerAnswerQuestion`).
extension MainTabView {
    @ViewBuilder
    func questionsDestination(_ destination: QuestionsDestination) -> some View {
        switch destination {
        case .topics:
            TopicsShelfView(
                viewModel: topicsViewModel,
                onOpenTopic: openTopic
            )
        case let .topic(key):
            TopicScreen(
                topicKey: key,
                viewModel: topicsViewModel,
                dailyChallenge: dailyChallengeViewModel,
                zoomNamespace: zoomNamespace,
                onAnswer: openPartnerAnswerFlow,
                onOpenChat: openTopicChat
            )
            // Hidden before the chat is pushed, like the Questions tab does, so the
            // chat opens at its final height and the topic stays still under the push.
            .keepsTabBarBottomInset(whileHidden: isOpeningTopicChat || gameChatReturn.isPending)
            .toolbarVisibility(isOpeningTopicChat || gameChatReturn.isPending ? .hidden : .visible, for: .tabBar)
        case let .questionChat(question):
            DailyQuestionChatPage(
                question: question,
                viewModel: dailyChallengeViewModel,
                privacySafetyService: dependencies.settingsPrivacyService,
                privacyOperationProvider: dependencies.settingsPrivacyOperationProvider,
                onReportedAndLeft: actions.leftRelationship
            )
            .id(question.id)
        }
    }

    /// Opens a topic. A private one (Flirt) asks first, until this person has said yes.
    func openTopic(_ key: String) {
        if topicsViewModel.needsPrivateTopicsConsent(toOpen: key) {
            privateTopicAwaitingConsent = topicsViewModel.topic(key)
        } else {
            questionsPath.append(.topic(key))
        }
    }

    /// The question asked before a private topic opens. "Not now" leaves it closed.
    func privateTopicConsentSheet(for topic: TopicSummary) -> some View {
        PrivateTopicConsentSheet(
            topicKey: topic.id,
            topicName: topic.title,
            viewModel: topicsViewModel,
            onConsented: {
                privateTopicAwaitingConsent = nil
                questionsPath.append(.topic(topic.id))
            }
        )
    }

    /// A private topic closes when the yes is taken back, here or on another phone.
    func closePrivateTopicsWithoutConsent() {
        questionsPath.removeAll { destination in
            guard case let .topic(key) = destination else { return false }
            return topicsViewModel.needsPrivateTopicsConsent(toOpen: key)
        }
    }

    func openTopics() {
        selection.wrappedValue = .questions
        questionsPath = [.topics]
    }

    /// The Topics shelf, with the topic on top for a link to one, such as the partner's from a call.
    func openTopics(for deepLink: PaeoniaDeepLink) {
        openTopics()
        if case let .topic(key) = deepLink { openTopic(key) }
    }

    /// A topic question's page, read from the phone first so it opens complete. The tab
    /// bar hides before the push, like on the Questions tab.
    func openTopicChat(_ question: DailyChallengeQuestion) {
        guard !isOpeningTopicChat else { return }
        withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) { isOpeningTopicChat = true }
        Task {
            await dailyChallengeViewModel.prepareChat(for: question)
            await Task.yield()
            // Left the topic while the chat read, so there is nothing to push it over.
            guard case .topic = questionsPath.last else {
                isOpeningTopicChat = false
                return
            }
            questionsPath.append(.questionChat(question))
        }
    }

    /// The tab bar comes back once the chat has left the stack.
    func restoreTabBarAfterTopicChat() {
        let isChatPushed = questionsPath.contains { destination in
            if case .questionChat = destination { true } else { false }
        }
        if !isChatPushed { isOpeningTopicChat = false }
    }

    /// The answer session for a topic question, in the cover the daily partner
    /// questions use.
    func topicAnswerSession(for question: DailyChallengeQuestion) -> some View {
        TopicAnswerSession(
            question: question,
            topics: topicsViewModel,
            dailyChallenge: dailyChallengeViewModel,
            privacySafetyService: dependencies.settingsPrivacyService,
            privacyOperationProvider: dependencies.settingsPrivacyOperationProvider,
            onReportedAndLeft: actions.leftRelationship,
            onClose: { partnerAnswerQuestion = nil }
        )
    }

    /// The Topics card's line, from the overview and the unread topic chats.
    var topicsHook: TopicsHook? {
        topicsViewModel.hook(
            partnerName: dailyChallengeParticipants.partnerName,
            unreadTopicChats: dailyChallengeViewModel.unreadChats.filter { $0.topicKey != nil }
        )
    }

    /// A chat notification for a topic question: today's questions and the history
    /// don't have it, so the topic is read instead.
    func topicChatQuestion(questionID: UUID) async -> DailyChallengeQuestion? {
        guard let topicKey = dailyChallengeViewModel.threadSummariesByQuestionID[questionID]?.topicKey else {
            return nil
        }
        return await topicsViewModel.chatQuestion(questionID: questionID, topicKey: topicKey)
    }
}
