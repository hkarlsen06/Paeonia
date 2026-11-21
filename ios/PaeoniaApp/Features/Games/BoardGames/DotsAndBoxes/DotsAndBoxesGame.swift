import SwiftUI

/// Dots and Boxes on the Games tab: its hub model and its screen.
enum DotsAndBoxesGame {
    /// A line snaps in. A closed box pops in after it, so only a line that
    /// closes a box takes `mine` or `partner`.
    static let timing = BoardGameMoveTiming(
        mine: .milliseconds(350),
        partner: .milliseconds(600),
        openLeadIn: .milliseconds(600),
        exact: { event, board in
            guard let board = board as? DotsAndBoxesBoard else { return nil }
            // The line was the last side of any box it touches that has an owner now.
            let closesBox = DotsAndBoxesBoard.boxes(touching: event.move).contains { board.boxes[$0] != nil }
            return closesBox ? nil : .seconds(DotsAndBoxesMotion.lineLanding)
        }
    )

    static func hubModel(dependencies: GamesDependencies) -> BoardGameHubModel<DotsAndBoxesBoard> {
        BoardGameHubModel(
            kind: .dotsAndBoxes,
            name: .dotsAndBoxesName,
            subtitle: .dotsAndBoxesHubSubtitle,
            timing: timing,
            dependencies: dependencies,
            artwork: { AnyView(DotsAndBoxesHubArtwork()) },
            screen: { AnyView(DotsAndBoxesScreen(viewModel: $0, history: $1)) },
            replayBoard: { AnyView(BoardGameReplayBoards.dotsAndBoxes($0)) }
        )
    }
}

struct DotsAndBoxesScreen: View {
    let viewModel: BoardGameViewModel<DotsAndBoxesBoard>
    let history: GameHistoryLink?

    var body: some View {
        BoardGameScreen(viewModel: viewModel, history: history) {
            DotsAndBoxesBoardView(
                board: viewModel.board,
                lastMove: viewModel.lastMove,
                styles: viewModel.styles,
                me: viewModel.me,
                canPlay: viewModel.canPlay,
                showsOutcome: viewModel.showsOutcome,
                bloomSeed: viewModel.bloomSeed,
                photo: viewModel.photo,
                partnerName: viewModel.partnerName,
                partnerLastTurn: viewModel.partnerLastTurn,
                onPlay: { line in Task { await viewModel.play(line) } }
            )
        }
    }
}
