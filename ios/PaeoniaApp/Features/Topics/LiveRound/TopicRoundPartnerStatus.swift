import Foundation

/// What the partner's card says in a live round, from whether they answered and where they are.
nonisolated enum TopicRoundPartnerStatus: Equatable, Sendable {
    /// The partner is somewhere else in Paeonia, or out of it, and has not opened this round.
    case notHereYet
    case thinking
    case lockedIn

    /// A partner whose place is unknown or hidden counts as thinking, as it did before the round knew
    /// where the partner is.
    init(hasAnswered: Bool, partner: PartnerState?, topicKey: String) {
        guard !hasAnswered else {
            self = .lockedIn
            return
        }
        switch partner {
        case let .here(presence):
            guard let place = presence.place else {
                self = .thinking
                return
            }
            if case let .round(round) = place, round.topicKey == topicKey {
                self = .thinking
            } else {
                self = .notHereYet
            }
        case .away:
            self = .notHereYet
        case .hidden, nil:
            self = .thinking
        }
    }

    var text: LocalizedStringResource {
        switch self {
        case .notHereYet: .topicsRoundStatusNotHereYet
        case .thinking: .topicsRoundStatusThinking
        case .lockedIn: .topicsRoundStatusLockedIn
        }
    }
}
