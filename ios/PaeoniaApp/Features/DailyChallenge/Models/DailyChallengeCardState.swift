import Foundation

nonisolated struct DailyChallengeCardState: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case loading
        case loadFailed(PaeoniaFailure)
        case noChallenge
        /// Today's question waits for the user's answer.
        case active(prompt: String)
        /// The user has answered today's question.
        case complete
    }

    var kind: Kind
    /// The partner has answered today's question. Before the user answers, their answer
    /// waits to be unlocked. After, it is ready to read.
    let hasPartnerAnsweredToday: Bool
    /// The partner has answered questions from earlier days that the user can still
    /// answer to see theirs.
    let hasEarlierQuestionsToAnswer: Bool

    /// A question from an earlier day the partner answered and the user can answer to
    /// unlock. The cards show it as a locked row with its short prompt. It carries no
    /// answer content.
    nonisolated struct LockedPartnerQuestion: Equatable, Identifiable, Sendable {
        let id: UUID
        let shortPrompt: String
        /// How many days before today the question was handed out.
        var daysAgo = 0
    }

    /// The most locked rows a card shows. Any others collapse into "and N more".
    static let maxLockedPartnerQuestions = 2

    /// The first waiting questions, in `earlierQuestionsAwaitingAnswer` order.
    let lockedPartnerQuestions: [LockedPartnerQuestion]
    /// How many waiting questions come after the rows above.
    let moreLockedPartnerQuestionCount: Int
    /// Today's short question, for the card once it is answered.
    var todayPrompt: String?
    /// This person's answer is still on the phone, so the partner's stays locked.
    var isOwnAnswerUnsent = false
    /// What the card on Us says once this person has opened the partner's answer.
    var exchange: DailyQuestionExchange?
    /// The card also says that the words can be hidden, on the first day they stand on Us.
    var showsHidingTip = false
    /// What is left of the exchange once this person has hidden it until the next question.
    var hiddenExchange: HiddenExchange?

    /// Nothing of what either wrote. A new message still says that it came.
    nonisolated struct HiddenExchange: Equatable, Sendable {
        var hasUnreadMessage = false
    }

    init(
        kind: Kind,
        hasPartnerAnsweredToday: Bool = false,
        hasEarlierQuestionsToAnswer: Bool = false,
        lockedPartnerQuestions: [LockedPartnerQuestion] = [],
        moreLockedPartnerQuestionCount: Int = 0
    ) {
        self.kind = kind
        self.hasPartnerAnsweredToday = hasPartnerAnsweredToday
        self.hasEarlierQuestionsToAnswer = hasEarlierQuestionsToAnswer
        self.lockedPartnerQuestions = lockedPartnerQuestions
        self.moreLockedPartnerQuestionCount = moreLockedPartnerQuestionCount
    }

    /// What the card says once the user has answered today's question, in the order the cases
    /// are checked: both have answered, questions from earlier days wait for the user's answer,
    /// or the partner has not answered yet. Today comes before the earlier questions, which have
    /// their own rows under the card.
    enum CompleteFollowUp: Equatable, Sendable {
        case earlierQuestionsToAnswer
        case waitingForPartner
        case bothAnswered
    }

    var completeFollowUp: CompleteFollowUp {
        if hasPartnerAnsweredToday { return .bothAnswered }
        if hasEarlierQuestionsToAnswer { return .earlierQuestionsToAnswer }
        return .waitingForPartner
    }
}
