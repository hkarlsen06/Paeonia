import Foundation

/// A screen the Games tab can open.
nonisolated enum GamesDestination: Hashable, Sendable {
    /// A game's main screen. Hub cards, the Us tab card, deep links and pushes open it.
    case game(GameKind)

    // Each game adds its other screens below, named with its Swift prefix.

    /// "Our drawings".
    case drawAndGuessHistory
    case drawAndGuessHistoryDetail(UUID)

    /// "Our stories".
    case storyChainHistory
    case storyChainHistoryDetail(UUID)
    /// "Our melds".
    case mindMeldHistory
    case mindMeldHistoryDetail(UUID)
    /// "What we know".
    case consensioHistory
    case consensioHistoryDetail(UUID)
    /// "Our guesses".
    case guessMySpotHistory
    /// "Our creatures".
    case exquisiteCorpseHistory
    case exquisiteCorpseHistoryDetail(UUID)
    /// A board game's "Past games", and one of them played again.
    case boardGameHistory(GameKind)
    case boardGameReplay(GameKind, gameNumber: Int)
}
