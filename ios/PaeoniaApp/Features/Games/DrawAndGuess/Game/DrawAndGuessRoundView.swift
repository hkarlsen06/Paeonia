import Foundation

/// One guess as the screens show it.
nonisolated struct DrawAndGuessAttemptView: Identifiable, Equatable, Sendable {
    let id: UUID
    let userID: UUID
    /// Lowercase on the server. Screens show capitals.
    let text: String
    let isCorrect: Bool
    let createdAt: Date
    /// Saved on this phone and not sent yet.
    let isPending: Bool
}

/// The current round with this phone's unsent moves applied. A guess or a give
/// up that is still queued already ends the round here, so the person never
/// waits for the network to see the result of what they did.
nonisolated struct DrawAndGuessRoundView: Identifiable, Equatable, Sendable {
    let id: UUID
    let drawerUserID: UUID
    let guesserUserID: UUID
    var state: DrawAndGuessRoundState
    let difficulty: DrawAndGuessDifficulty
    /// Lowercase.
    let word: String
    let points: Int
    let drawingMediaAssetID: UUID?
    var drawingAccessibilityText: String?
    /// The server has the drawing, or it is queued on this phone.
    var isDrawingSent: Bool
    let guesserFirstSeenAt: Date?
    /// When a queued correct guess was made, before the server confirms it.
    var localSolvedAt: Date?
    /// A queued correct guess carries the time the phone measured, until the server confirms.
    var solveMs: Int?
    /// A queued correct guess carries the tier the screen showed, until the server confirms.
    var speedBonus: Int
    /// A queued correct guess carries the phone's prediction, until the server confirms.
    var firstTryBonus: Int
    var hintsUsed: Int
    let drawerResultSeenAt: Date?
    let guesserResultSeenAt: Date?
    var attempts: [DrawAndGuessAttemptView]

    init(_ round: RemoteDrawAndGuessRound) {
        id = round.id
        drawerUserID = round.drawerUserID
        guesserUserID = round.guesserUserID
        state = round.state
        difficulty = round.difficulty
        word = round.word
        points = round.points
        drawingMediaAssetID = round.drawingMediaAssetID
        drawingAccessibilityText = round.drawingAccessibilityText
        isDrawingSent = round.drawingMediaAssetID != nil
        guesserFirstSeenAt = round.guesserFirstSeenAt
        localSolvedAt = nil
        solveMs = round.solveMs
        speedBonus = round.speedBonus
        firstTryBonus = round.firstTryBonus
        hintsUsed = round.hintsUsed
        drawerResultSeenAt = round.drawerResultSeenAt
        guesserResultSeenAt = round.guesserResultSeenAt
        attempts = round.attempts.map {
            DrawAndGuessAttemptView(
                id: $0.id,
                userID: $0.userID,
                text: $0.text,
                isCorrect: $0.correct,
                createdAt: $0.createdAt,
                isPending: false
            )
        }
    }

    /// A round the drawer started offline.
    init(pick: GamePickWordPayload, drawerUserID: UUID, guesserUserID: UUID) {
        id = pick.roundID
        self.drawerUserID = drawerUserID
        self.guesserUserID = guesserUserID
        state = .drawing
        difficulty = pick.choice
        word = pick.word.lowercased()
        points = pick.points
        drawingMediaAssetID = nil
        drawingAccessibilityText = nil
        isDrawingSent = false
        guesserFirstSeenAt = nil
        localSolvedAt = nil
        solveMs = nil
        speedBonus = 0
        firstTryBonus = 0
        hintsUsed = 0
        drawerResultSeenAt = nil
        guesserResultSeenAt = nil
        attempts = []
    }

    func isDrawer(_ userID: UUID) -> Bool {
        drawerUserID == userID
    }

    var isFinished: Bool {
        state.isFinished
    }

    /// The server has this person's "I have seen the result" for the round.
    func hasSeenResult(_ userID: UUID) -> Bool {
        (drawerUserID == userID ? drawerResultSeenAt : guesserResultSeenAt) != nil
    }
}
