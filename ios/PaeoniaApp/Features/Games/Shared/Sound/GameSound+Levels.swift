/// Bundled files share one loudness target. These levels describe their role in the app.
/// `event` plays a file at full volume. The developer chose the overall loudness against TikTok
/// at a comfortable volume (2026-11-30).
/// See docs/features/sounds.md before adding sounds or changing the balance.
nonisolated enum GameSoundLevel: Double, Sendable {
    /// Something the person may notice or not, such as the partner coming into the game.
    case hint = 0.21
    case subtle = 0.43
    case interaction = 0.71
    case event = 1
}

nonisolated extension GameSound {
    var level: GameSoundLevel {
        switch self {
        case .tick, .ludoStep, .heartbeat:
            .subtle
        case .tap, .climb, .leave, .mark, .ludoDieKnock, .ludoDieSettle, .connectFourDrop,
             .fold, .flip, .slide, .page, .piccanteSniff, .piccanteHide, .wave:
            .interaction
        case .send, .nudge, .uplift, .chime, .win, .bonus, .soft, .wrong, .stamp,
             .ludoCapture, .ludoHome, .piccanteBite, .piccanteBurn, .piccanteSameOne, .arrival:
            .event
        }
    }
}
