import Foundation

/// A step of the first day sequence that follows the pairing celebration. The order
/// here is the order they play in.
nonisolated enum PostPairingStep: String, Codable, CaseIterable, Sendable {
    /// Unwrap the drawing the partner made, then maybe draw one back.
    case gift
    /// Add the widget, for the person who started the couple and drew the first
    /// drawing before sign-in. Someone who draws back after the gift is asked there.
    case widget
    /// Confirm or set the day the couple got together.
    case date
    /// Pick when the daily questions arrive.
    case questionTime
    /// Whether to share the location, the last setup step, so the question is not
    /// left for a sheet over Home a moment later.
    case location
    /// The partner answered questions that wait for this person.
    case answerInvite
}

/// How far one person got through the first day sequence of one couple, saved on
/// this phone so an app kill resumes where it stopped.
nonisolated struct PostPairingProgress: Codable, Equatable, Sendable {
    /// Steps the person moved past. A gift counts as soon as it is opened, so it
    /// never plays twice.
    var finishedSteps: Set<PostPairingStep> = []
    /// The sequence is over and never shows again for this couple.
    var isFinished = false
}

/// What the steps are decided from. A fact that failed to load counts as false, so
/// its step is skipped instead of blocking the sequence.
nonisolated struct PostPairingFacts: Equatable, Sendable {
    /// The couple's active widget drawing is the partner's and has loaded.
    var hasGift = false
    /// The couple's start date as `yyyy-MM-dd`.
    var startedOn: String?
    /// This person joined with the partner's code. The partner sets the date, so
    /// this person only confirms it.
    var acceptedInvite = false
    /// This person's own drawing is on the couple's widget, and the widget is not on
    /// their Home Screen.
    var ownDrawingNeedsWidget = false
    var questionTimeIsOn: Bool?
    /// This person has not answered the location question for this couple, and iOS
    /// has not refused Paeonia location access.
    var locationQuestionDue = false
    var partnerAnswersWaiting = false
}

nonisolated enum PostPairingPlan {
    /// The steps still to play, in order.
    static func steps(for facts: PostPairingFacts, finished: Set<PostPairingStep>) -> [PostPairingStep] {
        PostPairingStep.allCases.filter { !finished.contains($0) && applies($0, facts) }
    }

    private static func applies(_ step: PostPairingStep, _ facts: PostPairingFacts) -> Bool {
        switch step {
        case .gift:
            facts.hasGift
        case .widget:
            // With a gift, drawing back asks for the widget there, and Later skips it.
            !facts.hasGift && !facts.acceptedInvite && facts.ownDrawingNeedsWidget
        case .date:
            // The person who started the couple sets the date, before sign-in or
            // here. The person who joined confirms it, and waits for it when it is
            // not set yet.
            facts.startedOn == nil || facts.acceptedInvite
        case .questionTime:
            facts.questionTimeIsOn == false
        case .location:
            facts.locationQuestionDue
        case .answerInvite:
            facts.partnerAnswersWaiting
        }
    }
}
