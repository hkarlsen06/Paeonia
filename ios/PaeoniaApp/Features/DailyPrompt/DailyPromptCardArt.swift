import Foundation

/// What the daily question looks like for a state: the picture card or the note, the color
/// of the wax seal, and whether the card glows. The views read this
/// so they hold no rules of their own.
nonisolated struct DailyPromptCardArt: Equatable, Sendable {
    enum Shape: Equatable, Sendable {
        /// The picture card with the sealed envelope, while there is something to do.
        /// It also stands in while the questions load, so the card does not jump.
        case hero
        /// The note for the partner's answer, once this person has answered
        /// (`DailyPromptNote`).
        case note
    }

    enum Seal: Equatable, Sendable {
        /// This person's color.
        case pink
        /// The partner's color, once the partner has answered today or left an earlier
        /// question to unlock: a letter from them waits.
        case lavender
    }

    let shape: Shape
    let seal: Seal
    /// The card glows while a question waits for this person.
    let glows: Bool

    /// This person has answered today's question and the partner has too, so the
    /// partner's answer can be read.
    static func partnerAnswersAreReadable(_ state: DailyChallengeCardState) -> Bool {
        state.kind == .complete && state.hasPartnerAnsweredToday
    }

    init(_ state: DailyChallengeCardState) {
        seal = state.hasPartnerAnsweredToday || state.hasEarlierQuestionsToAnswer ? .lavender : .pink
        switch state.kind {
        case .loading, .loadFailed:
            shape = .hero
            glows = false
        case .noChallenge, .active:
            shape = .hero
            glows = true
        case .complete:
            shape = .note
            glows = false
        }
    }
}

/// Keeps the card's picture as it was before today's question was answered, so the
/// seal can break on screen before the note comes out. The answer flow covers the card
/// while the state turns complete, so the card must not change behind the flow. Only
/// the picture waits. The words and the button show the answer at once.
nonisolated struct DailyPromptCardHold: Equatable, Sendable {
    /// The last state that showed a question to answer. Nil once released.
    private var lastActive: DailyChallengeCardState?

    /// Call on every state change.
    mutating func observe(_ state: DailyChallengeCardState) {
        switch state.kind {
        case .active:
            lastActive = state
        case .noChallenge, .loadFailed:
            // A new day started, so the old picture is out of date.
            lastActive = nil
        case .loading, .complete:
            break
        }
    }

    /// The card is complete but still shows its last active picture.
    func isHolding(for state: DailyChallengeCardState) -> Bool {
        state.kind == .complete && lastActive != nil
    }

    /// The picture the card draws. While holding it is the last active picture.
    func art(for state: DailyChallengeCardState) -> DailyPromptCardArt {
        guard isHolding(for: state), let last = lastActive else { return DailyPromptCardArt(state) }
        return DailyPromptCardArt(last)
    }

    /// Lets the card show its real state.
    mutating func release() {
        lastActive = nil
    }
}
