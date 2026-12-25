import Foundation
import Testing
@testable import PaeoniaApp

extension GameFixture {
    /// `me` guesses the drawing the partner sent.
    static var guessing: RemoteDrawAndGuessState {
        state(
            settings: settings(),
            game: game(state: .guessing, turn: me),
            round: round(state: .guessing, drawer: partner, hasDrawing: true)
        )
    }
}

/// A free tile with `letter` on it.
@MainActor
func tile(_ letter: Character, in viewModel: DrawAndGuessViewModel) throws -> DrawAndGuessTile {
    let used = viewModel.slots.placedTileIDs
    return try #require(viewModel.tiles.first { $0.letter == letter && !used.contains($0.id) })
}

/// Places the tiles that spell `word`.
@MainActor
func typeWord(_ word: String, into viewModel: DrawAndGuessViewModel) throws {
    for letter in word.uppercased() where letter != " " {
        viewModel.placeTile(try tile(letter, in: viewModel))
    }
}

/// The guess waiting to be sent, once the view model has queued it.
@MainActor
func queuedGuess(_ environment: GamesTestEnvironment) async throws -> GameGuessPayload {
    var queued: [PendingSyncOperationSnapshot] = []
    for _ in 0..<200 {
        queued = await environment.queued(.submitGameGuess)
        if !queued.isEmpty { break }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return try JSONDecoder().decode(GameGuessPayload.self, from: try #require(queued.first?.requestData))
}
