import Foundation

/// The answers of one topic as the server last sent them. It holds what a search can find and nothing
/// more: the questions this person has answered and nobody put aside, and the partner's answer only once
/// this person has opened it.
nonisolated struct ArchivedTopic: Codable, Equatable, Sendable {
    let isPrivate: Bool
    let questions: [DailyQuestionRow]
    let answers: [DailyAnswerDetailRow]
    let readAt: Date

    /// `seen` has the rounds opened on this phone (`DailyQuestionRow.hasOpened`).
    init(_ detail: RemoteTopicDetail, seen: Set<UUID>, readAt: Date) {
        isPrivate = detail.topic.isPrivate
        questions = detail.questions.filter { !$0.isSkipped }.compactMap { question in
            guard var row = question.row, row.ownAnswerID != nil else { return nil }
            row.topicKey = detail.topic.topicKey
            return row
        }
        answers = detail.answerDetails.opened(in: questions, seen: seen)
        self.readAt = readAt
    }

    /// An answer came without the key that opens it.
    var hasUnreadable: Bool { answers.contains { $0.unreadable == true } }
}

nonisolated extension DailyQuestionRow {
    /// Both have answered, and this person has not opened the partner's answer yet, on any device or on
    /// this phone (`seen`). The app keeps it for its reveal, by the same rule as
    /// `DailyChallengeQuestion.hasNewPartnerAnswer`.
    func hasNewPartnerAnswer(seen: Set<UUID>) -> Bool {
        ownAnswerID != nil && partnerAnswerID != nil && partnerAnswerSeenAt == nil && !seen.contains(instanceID)
    }

    /// This person's own answer, or the partner's once this person has opened it.
    func hasOpened(_ answer: DailyAnswerDetailRow, seen: Set<UUID>) -> Bool {
        guard answer.instanceID == instanceID, answer.canViewAnswer else { return false }
        if answer.isOwnAnswer { return true }
        // The details can include a reply that arrived after the question list was read.
        return ownAnswerID != nil && partnerAnswerID == answer.answerID && !hasNewPartnerAnswer(seen: seen)
    }
}

nonisolated extension [DailyAnswerDetailRow] {
    func opened(in rounds: [DailyQuestionRow], seen: Set<UUID>) -> [DailyAnswerDetailRow] {
        let rounds = Dictionary(rounds.map { ($0.instanceID, $0) }, uniquingKeysWith: { first, _ in first })
        return filter { rounds[$0.instanceID]?.hasOpened($0, seen: seen) == true }
    }
}
