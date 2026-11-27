/// Bundled files share one loudness target. These levels describe their role in the app.
/// See docs/game-audio.md before adding sounds or changing the balance.
nonisolated enum GameSoundLevel: Double, Sendable {
    /// Something the person may notice or not, such as the partner coming into the game.
    case hint = 0.12
    case subtle = 0.24
    case interaction = 0.4
    case event = 0.56
}

nonisolated extension GameSound {
    var level: GameSoundLevel {
        switch self {
        case .tick, .ludoStep, .heartbeat:
            .subtle
        case .tap, .climb, .leave, .mark, .ludoDieKnock, .ludoDieSettle, .connectFourDrop,
             .fold, .flip, .slide, .page, .piccanteLift, .piccanteSniff, .piccanteHide, .wave:
            .interaction
        case .send, .nudge, .uplift, .chime, .win, .bonus, .soft, .wrong, .stamp,
             .ludoCapture, .ludoHome, .piccanteBite, .piccanteBurn, .piccanteSameOne:
            .event
        }
    }
}
