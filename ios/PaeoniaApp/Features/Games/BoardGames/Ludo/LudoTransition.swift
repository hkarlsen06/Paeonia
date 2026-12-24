/// Which pawn a move uses. `pass` is the move when no pawn can move.
package nonisolated enum LudoChoice: Int, Sendable {
    case first = 0
    case second = 1
    case pass = 2
}

/// A place a pawn can stand.
package nonisolated enum LudoSquare: Equatable, Sendable {
    case base(BoardPlayer, slot: Int)
    /// A square of the shared track, 0...51.
    case track(Int)
    /// A square of the player's own home column, step 1...5.
    case homeColumn(BoardPlayer, step: Int)
    case home(BoardPlayer)
}

/// What one move does, for animation.
package nonisolated struct LudoTransition: Equatable, Sendable {
    package let player: BoardPlayer
    package let die: Int
    package let choice: LudoChoice
    /// The pawn that moved, as a `pawnIndex`. Nil for a pass.
    package let pawn: Int?
    /// Every square the pawn steps on in order, the last one included. Empty for a pass.
    package let path: [LudoSquare]
    /// Partner pawns sent back to their base, as pawn indexes in ascending order.
    package let sentHome: [Int]
    /// Whether the same player rolls again, also after a missed 6 with tries left. False when the move ends the game.
    let rollsAgain: Bool
}

nonisolated extension LudoBoard {
    /// Where the pawn with this `pawnIndex` stands. A pawn in the base has the
    /// base slot of its position among its player's pawns.
    package func square(ofPawn index: Int) -> LudoSquare {
        let player: BoardPlayer = index < Self.pawnsPerPlayer ? .one : .two
        return Self.square(player: player, pawn: index % Self.pawnsPerPlayer, progress: progress[index])
    }

    /// Where each pawn `next` can move with `die` would land, with the pawn's
    /// number, while they pick one. Two pawns that would land on one square give
    /// it once. Empty for a pass and once the game is over.
    package func landings(die: Int) -> [(pawn: Int, square: LudoSquare)] {
        var landings: [(pawn: Int, square: LudoSquare)] = []
        for choice in legalChoices(die: die) where choice != .pass {
            guard let square = transition(Self.move(die: die, choice: choice))?.path.last,
                  !landings.contains(where: { $0.square == square })
            else { continue }
            landings.append((choice.rawValue, square))
        }
        return landings
    }

    /// What one move does, or nil when the move is illegal.
    package func transition(_ move: Int) -> LudoTransition? {
        resolve(move)?.transition
    }

    package static func square(player: BoardPlayer, pawn: Int, progress: Int) -> LudoSquare {
        if progress == 0 { return .base(player, slot: pawn) }
        if progress == homeProgress { return .home(player) }
        if let square = trackSquare(of: player, progress: progress) { return .track(square) }
        return .homeColumn(player, step: progress - lastTrackProgress)
    }

    /// The board and transition after `move`, or nil when it is illegal.
    package func resolve(_ move: Int) -> (board: LudoBoard, transition: LudoTransition)? {
        guard outcome == nil,
              let (die, choice) = Self.decode(move),
              legalChoices(die: die).contains(choice) else { return nil }
        let mover = next
        var progress = progress
        var pawn: Int?
        var path: [LudoSquare] = []
        var sentHome: [Int] = []

        if choice != .pass {
            let index = Self.pawnIndex(mover, choice.rawValue)
            let from = progress[index]
            let to = from == 0 ? 1 : from + die
            progress[index] = to
            pawn = index
            path = ((from + 1)...to).map { Self.square(player: mover, pawn: choice.rawValue, progress: $0) }
            sentHome = pawnsSentHome(
                byLandingOn: Self.trackSquare(of: mover, progress: to),
                partner: mover.other,
                in: progress
            )
            sentHome.forEach { progress[$0] = 0 }
        }

        let outcome = Self.outcome(after: mover, progress: progress, moveCount: moveCount + 1)
        // A pass ends the turn, a 6 included, except a missed 6 with no pawn out and tries left.
        let rollsAgain = outcome == nil && ((die == Self.dieFaces && choice != .pass) || !sentHome.isEmpty
            || path.last == .home(mover) || missedSixes(after: choice) > 0)
        let board = LudoBoard(
            progress: progress,
            next: rollsAgain || outcome?.winner != nil ? mover : mover.other,
            missedSixes: missedSixes(after: choice), moveCount: moveCount + 1,
            outcome: outcome
        )
        return (board, LudoTransition(
            player: mover,
            die: die,
            choice: choice,
            pawn: pawn,
            path: path,
            sentHome: sentHome,
            rollsAgain: rollsAgain
        ))
    }

    /// The missed 6s `next` counts after `choice`. With no pawn out a pass is a
    /// missed 6, and the third one starts the count over as the turn passes.
    /// A win once both of `mover`'s pawns are home, otherwise a draw at `maxMoves`.
    private static func outcome(after mover: BoardPlayer, progress: [Int], moveCount: Int) -> BoardOutcome? {
        if (0..<pawnsPerPlayer).allSatisfy({ progress[pawnIndex(mover, $0)] == homeProgress }) {
            return BoardOutcome(winner: mover, line: [])
        }
        return moveCount >= maxMoves ? BoardOutcome(winner: nil, line: []) : nil
    }

    private func missedSixes(after choice: LudoChoice) -> Int {
        guard choice == .pass, hasNoPawnOut(next) else { return 0 }
        return (missedSixes + 1) % Self.triesInBase
    }

    /// The partner pawns a pawn landing on `square` sends home. That is every partner pawn on the track
    /// square, unless the square is safe.
    private func pawnsSentHome(byLandingOn square: Int?, partner: BoardPlayer, in progress: [Int]) -> [Int] {
        guard let square, !Self.safeSquares.contains(square) else { return [] }
        return (0..<Self.pawnsPerPlayer)
            .map { Self.pawnIndex(partner, $0) }
            .filter { Self.trackSquare(of: partner, progress: progress[$0]) == square }
    }
}
