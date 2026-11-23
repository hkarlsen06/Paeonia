import Foundation

/// The topics' side of live rounds: which topics a round can use and which question it asks.
extension TopicsViewModel {
    /// The topics the round picker shows. A private topic shows only after this person's yes.
    var roundTopics: [TopicSummary] {
        overview.filter { !$0.isPrivate || hasPrivateTopicsConsent }
    }

    /// Where a round in the topic would start. The picker opens each topic first, so its questions load.
    func roundStart(in key: String) -> TopicRoundStart {
        guard items[key] != nil else { return .loading }
        guard let item = sections(for: key).roundQuestion() else { return .done }
        return .ready(TopicRound(topicKey: key, questionID: item.question.questionID))
    }

    /// The round's question as this phone has it, or nil until its topic has loaded.
    func roundItem(_ round: TopicRound) -> TopicQuestionItem? {
        displayedItems(for: round.topicKey).first { $0.question.questionID == round.questionID }
    }

    /// The round after `round` in its topic, or nil when no question is left for one.
    func round(after round: TopicRound) -> TopicRound? {
        let current = roundItem(round)
        return sections(for: round.topicKey).roundQuestion(after: current).map {
            TopicRound(topicKey: round.topicKey, questionID: $0.question.questionID)
        }
    }
}
