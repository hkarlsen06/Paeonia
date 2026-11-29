import Foundation

/// One question of a topic that both partners answer at the same time during a call, then see
/// together. Both phones share it over the call (`CallTogether.round`), so the partner's round
/// screen moves with this one.
nonisolated struct TopicRound: Hashable, Codable, Sendable {
    let topicKey: String
    /// The question in the catalog (`DailyChallengeQuestion.questionID`), the same on both phones.
    let questionID: UUID
}

/// How a person answers in a round: one of two options, one of the two of them, or a few words.
/// The call holds the microphone, so a question that takes only a voice note or a photo is never
/// asked in a round.
nonisolated enum TopicRoundComposer: Equatable, Sendable {
    case pick(DailyAnswerOptions)
    case partnerChoice
    case text

    init?(_ question: DailyChallengeQuestion) {
        let kinds = question.composableAnswerKinds
        if kinds.contains(.eitherOr), let options = question.options {
            self = .pick(options)
        } else if kinds.contains(.partnerChoice) {
            self = .partnerChoice
        } else if kinds.contains(.text) {
            self = .text
        } else {
            return nil
        }
    }

    /// The kind the daily challenge sends the draft as.
    var answerKind: DailyChallengeAnswerKind {
        switch self {
        case .pick: .eitherOr
        case .partnerChoice: .partnerChoice
        case .text: .text
        }
    }
}

nonisolated extension DailyChallengeQuestion {
    /// A round can ask this question.
    var isRoundQuestion: Bool {
        TopicRoundComposer(self) != nil
    }
}

/// Whether the two answers of a round are the same. Only a pick can match: the same option of two,
/// or the same person. A partner choice stores who was picked, so "me" on one phone and "you" on the
/// other is the same answer.
nonisolated enum TopicRoundMatch: Equatable, Sendable {
    case same
    case different
    /// Words, which are not compared.
    case none

    init(own: DailyQuestionAnswerDetail, partner: DailyQuestionAnswerDetail) {
        if let mine = own.selectedOption, let theirs = partner.selectedOption {
            self = mine == theirs ? .same : .different
        } else if let mine = own.selectedUserID, let theirs = partner.selectedUserID {
            self = mine == theirs ? .same : .different
        } else {
            self = .none
        }
    }
}

/// Where a round's question stands on this phone.
nonisolated enum TopicRoundPhase: Equatable, Sendable {
    /// This person has not locked in an answer.
    case answering
    /// This person's answer is sent or on its way, and the partner's answer can't be read yet.
    case lockedIn
    /// Both answers can be read.
    case revealed(TopicRoundMatch)

    /// `isSending` is true while this person's answer is saved on the phone and still on its way.
    init(_ question: DailyChallengeQuestion, isSending: Bool) {
        if question.hasRevealedPartnerAnswer, let own = question.ownAnswerDetail,
           let partner = question.partnerAnswerDetail {
            self = .revealed(TopicRoundMatch(own: own, partner: partner))
        } else if question.hasOwnAnswer || isSending {
            self = .lockedIn
        } else {
            self = .answering
        }
    }

    var isRevealed: Bool {
        if case .revealed = self { true } else { false }
    }
}

/// Where a round in one topic would start.
nonisolated enum TopicRoundStart: Equatable, Sendable {
    /// The phone has not read the topic's questions yet.
    case loading
    case ready(TopicRound)
    /// No question nobody has started is left that a round can ask.
    case done
}

nonisolated extension TopicSections {
    /// The question a round asks first, or next after `current`: the first in the topic's order that
    /// nobody has started and a round can ask. The order is the topic's, so both phones pick the same.
    func roundQuestion(after current: TopicQuestionItem? = nil) -> TopicQuestionItem? {
        upNext.first { item in
            guard item.question.isRoundQuestion else { return false }
            guard let current else { return true }
            return (item.sortOrder, item.question.questionKey) > (current.sortOrder, current.question.questionKey)
        }
    }
}
