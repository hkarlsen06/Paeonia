/// Player one started the game and always moves first.
package nonisolated enum BoardPlayer: Int, Codable, Hashable, Sendable {
    case one = 1
    case two = 2

    package var other: BoardPlayer {
        self == .one ? .two : .one
    }
}

/// A finished game. `winner` is nil for a draw. `line` lists the board indexes
/// to highlight in ascending order, and is empty for a draw.
package nonisolated struct BoardOutcome: Equatable, Hashable, Sendable {
    package let winner: BoardPlayer?
    package let line: [Int]

    package init(winner: BoardPlayer?, line: [Int]) {
        self.winner = winner
        self.line = line
    }
}

/// The rules of a two-player board game, played one integer move at a time.
/// The server runs the same rules, so the phone can show a move at once and
/// queue it offline. A move the rules call illegal must never reach the server.
package nonisolated protocol BoardGameRules: Equatable, Sendable {
    /// Moves are integers in `0..<moveLimit`.
    static var moveLimit: Int { get }
    /// The empty board before the first move.
    static var initial: Self { get }
    /// Who moves next. Meaningless once `outcome` is set.
    var next: BoardPlayer { get }
    var outcome: BoardOutcome? { get }
    /// The board after `next` makes `move`, or nil when the move is illegal.
    func applying(_ move: Int) -> Self?
}

nonisolated extension BoardGameRules {
    package func isLegal(_ move: Int) -> Bool {
        applying(move) != nil
    }

    /// Replays a whole game from the empty board. Nil if any move is illegal.
    package static func replay(_ moves: [Int]) -> Self? {
        var board = initial
        for move in moves {
            guard let after = board.applying(move) else { return nil }
            board = after
        }
        return board
    }

    /// Who made each move, in order. Dots and Boxes can give a player two moves
    /// in a row. Nil if any move is illegal.
    package static func movers(_ moves: [Int]) -> [BoardPlayer]? {
        var board = initial
        var players: [BoardPlayer] = []
        players.reserveCapacity(moves.count)
        for move in moves {
            guard let after = board.applying(move) else { return nil }
            players.append(board.next)
            board = after
        }
        return players
    }

    /// The moves of `player`'s latest turn: the run of moves at the end that
    /// they made. A Dots and Boxes turn can hold several lines, because closing a
    /// box gives the player another move. Empty when the last move is not
    /// theirs, when there are no moves, or when any move is illegal.
    package static func lastTurn(of moves: [Int], by player: BoardPlayer) -> Set<Int> {
        guard let players = movers(moves) else { return [] }
        let turn = zip(moves, players).reversed().prefix { $0.1 == player }
        return Set(turn.map(\.0))
    }
}
