/// Ludo with two pawns each on the classic cross board. The server runs the
/// same rules in `backend/convex/lib/ludo.ts`, and both have the same fixture
/// games. The rules are in `docs/games/ludo.md`.
///
/// Each pawn has a progress. 0 is the base, 1 to 51 is the shared track at
/// square `(start + progress - 1) % 52`, 52 to 56 is the pawn's own home column
/// and 57 is home. A move is `(die - 1) * 3 + choice`: the roll is part of the
/// move, so the rules use no randomness.
package nonisolated struct LudoBoard: BoardGameRules {
    package static let pawnsPerPlayer = 2
    package static let homeProgress = 57
    package static let trackLength = 52
    /// The last progress on the shared track. Progress 52 to 56 is the home column.
    static let lastTrackProgress = 51
    package static let dieFaces = 6
    /// Rolls a player gets to throw a 6 while no pawn of theirs is out.
    static let triesInBase = 3
    /// A game ends as a draw at this many moves, as on the server (`LUDO_MAX_MOVES`).
    /// A phone picks its own rolls, so without it a player who keeps sending the
    /// partner's pawns back could make a game that never ends.
    static let maxMoves = 1_000
    package static let moveLimit = dieFaces * 3
    /// The four start squares and the square 8 past each. A pawn on one can't be sent home.
    package static let safeSquares: Set<Int> = [0, 8, 13, 21, 26, 34, 39, 47]
    package static let initial = LudoBoard(
        progress: Array(repeating: 0, count: pawnsPerPlayer * 2),
        next: .one,
        outcome: nil
    )

    /// Progress 0...57 per pawn. Player one's pawns are 0 and 1, player two's are 2 and 3.
    package let progress: [Int]
    /// Who rolls next. After a 6 that moved a pawn, a capture, a pawn reaching
    /// home or a missed 6 with tries left it is the mover again.
    package let next: BoardPlayer
    /// The rolls in a row `next` has passed with no pawn out.
    var missedSixes = 0
    /// The moves so far, for `maxMoves`.
    package var moveCount = 0
    package let outcome: BoardOutcome?

    package init(
        progress: [Int],
        next: BoardPlayer,
        missedSixes: Int = 0,
        moveCount: Int = 0,
        outcome: BoardOutcome?
    ) {
        self.progress = progress
        self.next = next
        self.missedSixes = missedSixes
        self.moveCount = moveCount
        self.outcome = outcome
    }

    static func startSquare(of player: BoardPlayer) -> Int {
        player == .one ? 0 : trackLength / 2
    }

    package static func pawnIndex(_ player: BoardPlayer, _ pawn: Int) -> Int {
        (player.rawValue - 1) * pawnsPerPlayer + pawn
    }

    /// The track square for a progress of 1 to 51, or nil when the pawn is in the base, a home column or home.
    package static func trackSquare(of player: BoardPlayer, progress: Int) -> Int? {
        guard (1...lastTrackProgress).contains(progress) else { return nil }
        return (startSquare(of: player) + progress - 1) % trackLength
    }

    package static func move(die: Int, choice: LudoChoice) -> Int {
        (die - 1) * 3 + choice.rawValue
    }

    /// The die and choice inside a move, or nil when `move` is not in `0..<18`.
    package static func decode(_ move: Int) -> (die: Int, choice: LudoChoice)? {
        guard (0..<moveLimit).contains(move), let choice = LudoChoice(rawValue: move % 3) else { return nil }
        return (move / 3 + 1, choice)
    }

    /// Whether a pawn at `progress` can move by `die`. A pawn in the base needs
    /// a 6, and a pawn needs the exact number to reach home.
    static func canMove(progress: Int, die: Int) -> Bool {
        progress == 0 ? die == dieFaces : progress + die <= homeProgress
    }

    /// Whether every pawn of `player` is in the base or home, so only a 6 can move one.
    func hasNoPawnOut(_ player: BoardPlayer) -> Bool {
        (0..<Self.pawnsPerPlayer).allSatisfy { [0, Self.homeProgress].contains(progress[Self.pawnIndex(player, $0)]) }
    }

    /// The moves `next` can make with `die`: the movable pawns, or `[.pass]`.
    /// Empty once the game is over. Two pawns on one square both appear.
    package func legalChoices(die: Int) -> [LudoChoice] {
        guard outcome == nil else { return [] }
        let movable = [LudoChoice.first, .second].filter {
            Self.canMove(progress: progress[Self.pawnIndex(next, $0.rawValue)], die: die)
        }
        return movable.isEmpty ? [.pass] : movable
    }

    package func applying(_ move: Int) -> LudoBoard? {
        resolve(move)?.board
    }
}
