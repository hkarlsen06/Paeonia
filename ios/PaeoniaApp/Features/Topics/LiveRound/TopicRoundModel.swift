import SwiftUI

/// One round screen during a call, from the topic picked until it closes. Answers are ordinary topic
/// answers through `DailyChallengeViewModel`, so they count on the shelf and their chat is the
/// question's. The phase comes from the question and the send queue (`TopicRoundPhase`). The match
/// count belongs to this screen and starts over when it opens again.
@Observable
final class TopicRoundModel: Identifiable {
    enum Step: Equatable {
        case question(TopicRound)
        /// No question nobody has started is left in the topic for a round.
        case finished(topicKey: String)
    }

    let topics: TopicsViewModel
    let dailyChallenge: DailyChallengeViewModel
    private(set) var step: Step
    /// Picks that came out the same on this screen.
    private(set) var matches = 0
    /// Picks revealed on this screen. The match count shows from the first.
    private(set) var revealedPicks = 0
    @ObservationIgnored private var scoredQuestionIDs: Set<UUID> = []
    private let lock: AppLockModel

    init(
        round: TopicRound,
        topics: TopicsViewModel,
        dailyChallenge: DailyChallengeViewModel,
        lock: AppLockModel = .shared
    ) {
        step = .question(round)
        self.topics = topics
        self.dailyChallenge = dailyChallenge
        self.lock = lock
    }

    var round: TopicRound? {
        if case let .question(round) = step { round } else { nil }
    }

    var topicKey: String {
        switch step {
        case let .question(round): round.topicKey
        case let .finished(topicKey): topicKey
        }
    }

    var topic: TopicSummary? {
        topics.topic(topicKey)
    }

    /// The topic's first read failed with nothing on the phone to show.
    var loadFailure: PaeoniaFailure? {
        topics.failedTopics[topicKey]
    }

    var question: DailyChallengeQuestion? {
        round.flatMap(topics.roundItem)?.question
    }

    var phase: TopicRoundPhase {
        guard let question else { return .answering }
        return TopicRoundPhase(question, isSending: dailyChallenge.isSending(question.id))
    }

    var composer: TopicRoundComposer? {
        question.flatMap(TopicRoundComposer.init)
    }

    var participants: DailyChallengeParticipants {
        dailyChallenge.participants
    }

    /// This person's answer failed to send at least once and waits on the phone for the send queue.
    var isHeldOnPhone: Bool {
        question.map { dailyChallenge.isHeldOnPhone($0.id) } ?? false
    }

    var showsMatchCount: Bool {
        revealedPicks > 0
    }

    // MARK: - Composing

    var optionSelection: DailyAnswerOption? {
        question.flatMap { dailyChallenge.optionChoiceSelection(for: $0.id) }
    }

    var personSelection: UUID? {
        question.flatMap { dailyChallenge.partnerChoiceSelection(for: $0.id) }
    }

    var text: String {
        get { question.map { dailyChallenge.draftText(for: $0.id) } ?? "" }
        set {
            guard let question else { return }
            useRoundComposer(for: question)
            dailyChallenge.setDraftText(newValue, for: question.id)
        }
    }

    func select(_ option: DailyAnswerOption?) {
        guard let question, phase == .answering else { return }
        useRoundComposer(for: question)
        dailyChallenge.setOptionChoice(option, for: question.id)
    }

    func select(person userID: UUID?) {
        guard let question, phase == .answering else { return }
        useRoundComposer(for: question)
        dailyChallenge.setPartnerChoice(userID, for: question.id)
    }

    var canLockIn: Bool {
        guard let question, phase == .answering, dailyChallenge.submittingQuestionID == nil else { return false }
        return dailyChallenge.hasDraftToSubmit(for: question)
    }

    /// Sends the answer through the daily send queue, which keeps it on the phone until it lands.
    /// It can't be changed after this, as in Mind Meld.
    func lockIn() async {
        guard canLockIn, let question else { return }
        await dailyChallenge.submitAnswer(for: question)
        if phase != .answering { PaeoniaHaptics.answerSent() }
    }

    /// A question with more than one kind and no combined composer sends the kind picked last, so the
    /// round's kind is picked before its draft changes.
    private func useRoundComposer(for question: DailyChallengeQuestion) {
        guard !question.usesCombinedCompose, let composer = TopicRoundComposer(question),
              dailyChallenge.composeKind(for: question) != composer.answerKind
        else { return }
        dailyChallenge.setComposeKind(composer.answerKind, for: question.id)
    }

    // MARK: - Moving on

    /// The topic's next question nobody has started, or the finished step when none is left.
    func next() {
        guard let round else { return }
        step = topics.round(after: round).map(Step.question) ?? .finished(topicKey: round.topicKey)
    }

    /// The partner moved their round, so this screen moves with it.
    func follow(_ round: TopicRound) {
        step = .question(round)
    }

    // MARK: - Reveal

    /// The question whose answers show turned over, nil while either is still answering and while the
    /// App Lock covers them.
    var revealedQuestionID: UUID? {
        phase.isRevealed && !lock.isCovering ? question?.id : nil
    }

    /// Both answers are on screen, so the partner's counts as seen, as in its chat.
    func markRevealedSeen() {
        guard let question, revealedQuestionID != nil else { return }
        dailyChallenge.markPartnerAnswerSeen(question)
    }

    /// The answers turned over on this screen. Counts a pick once per question, plays its sound and
    /// tap, and says the answers for VoiceOver.
    func revealed() {
        guard let question, case let .revealed(match) = phase,
              scoredQuestionIDs.insert(question.id).inserted
        else { return }
        switch match {
        case .same:
            revealedPicks += 1
            matches += 1
            PaeoniaHaptics.partnerChoiceMatched()
            GameSound.win.play(in: .app)
        case .different:
            revealedPicks += 1
            PaeoniaHaptics.answerRevealed()
            GameSound.soft.play(in: .app)
        case .none:
            PaeoniaHaptics.answerRevealed()
            GameSound.chime.play(in: .app)
        }
        ScreenAnnouncement(revealAnnouncement).post()
    }

    /// What the cards say once they turn over: the picked option, the picked person, or the words.
    func answer(_ detail: DailyQuestionAnswerDetail?) -> String? {
        guard let detail else { return nil }
        if detail.unreadable == true { return String(localized: .dailyAnswerUnavailableHere) }
        if let option = detail.selectedOption {
            return detail.selectedOptionLabel ?? question?.options?.label(for: option)
        }
        if let userID = detail.selectedUserID {
            return participants.name(for: userID)
        }
        return detail.textBody
    }

    var ownAnswer: String? {
        phase.isRevealed ? answer(question?.ownAnswerDetail) : nil
    }

    var partnerAnswer: String? {
        phase.isRevealed ? answer(question?.partnerAnswerDetail) : nil
    }

    /// The line under the turned cards when it says more than the cards: the same pick, or two people
    /// who each picked themselves or each other. Two different options and words get none.
    var revealHeadline: String? {
        guard let question, case let .revealed(match) = phase,
              let own = question.ownAnswerDetail, question.partnerAnswerDetail != nil
        else { return nil }
        switch match {
        case .same:
            return String(localized: .topicsRoundRevealSame)
        case .none:
            return nil
        case .different:
            guard own.selectedUserID != nil else { return nil }
            return String(localized: own.selectedUserID == participants.currentUserID
                ? .topicsRoundRevealBothThemselves : .topicsRoundRevealEachOther)
        }
    }

    private var revealAnnouncement: String {
        let answers = String(localized: .topicsRoundRevealA11Y(
            ownAnswer ?? "", participants.partnerName, partnerAnswer ?? ""
        ))
        return [revealHeadline, answers].compactMap(\.self).joined(separator: " ")
    }
}
