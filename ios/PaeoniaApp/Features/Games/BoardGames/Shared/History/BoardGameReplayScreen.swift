import SwiftUI

/// What a replay hands the game's own board view.
struct BoardGameReplayBoard<Board: BoardGameRules> {
    let board: Board
    let lastMove: BoardMoveEvent?
    let styles: BoardPieceStyles
    let me: BoardPlayer
    let showsOutcome: Bool
    let bloomSeed: String
    let partnerName: String
}

/// Opens one game from "Past games". The route carries only the game's number,
/// so the game comes from the list the person tapped it in.
struct BoardGameReplayHost<Board: BoardGameRules>: View {
    let history: BoardGameHistoryViewModel
    let players: BoardGameViewModel<Board>
    let gameNumber: Int
    let boardView: (BoardGameReplayBoard<Board>) -> AnyView

    @State private var isRetrying = false

    var body: some View {
        let game = history.game(numbered: gameNumber)
        // The background sits under both states, so the crossfade between them does not dip.
        ZStack {
            if let game {
                BoardGameReplayScreen(game: game, players: players, boardView: boardView)
            } else if history.isLoading || isRetrying {
                GameLoadingIndicator()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .task { await history.load() }
            } else {
                PaeoniaScreenScroll {
                    PaeoniaLoadFailureView(
                        failure: history.loadFailure ?? .other,
                        offlineMessage: .boardGamesHistoryOfflineMessage,
                        failedMessage: .boardGamesHistoryFailedMessage
                    ) {
                        Button {
                            Task {
                                isRetrying = true
                                await history.load()
                                isRetrying = false
                            }
                        } label: {
                            Text(.commonTryAgain)
                        }
                        .buttonStyle(PaeoniaSecondaryButtonStyle())
                        .frame(maxWidth: PaeoniaSpacing.focusedContentWidth)
                        .accessibilityIdentifier("boardGames.replay.retry")
                    }
                    .contentMargins(for: .container, edges: .horizontal)
                }
            }
        }
        .paeoniaScreenBackground(.paeoniaBackgroundSecondary)
        .animation(PaeoniaMotion.stateChange, value: game != nil)
        .animation(PaeoniaMotion.stateChange, value: history.isLoading || isRetrying)
    }
}

/// A finished game played again: the players, the board, the bet, and a play
/// button with a slider to jump to any move. It starts playing when it opens.
struct BoardGameReplayScreen<Board: BoardGameRules>: View {
    let players: BoardGameViewModel<Board>
    let boardView: (BoardGameReplayBoard<Board>) -> AnyView

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model: BoardGameReplayModel<Board>

    init(
        game: RemoteBoardGameHistoryGame,
        players: BoardGameViewModel<Board>,
        boardView: @escaping (BoardGameReplayBoard<Board>) -> AnyView
    ) {
        self.players = players
        self.boardView = boardView
        _model = State(initialValue: BoardGameReplayModel(game: game, userID: players.currentUserID))
    }

    var body: some View {
        GameFocusedLayout(fillsHeight: true, contentWidth: PaeoniaSpacing.readableContentWidth) {
            replay
        } bottom: {
            controls
        }
        .paeoniaScreenBackground(.paeoniaBackgroundSecondary)
        .navigationTitle(Text(.boardGamesReplayTitle(model.game.gameNumber)))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.paeoniaBackgroundSecondary, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .preferredColorScheme(.dark)
        .onAppear { model.play() }
        .onDisappear { model.pause() }
        .accessibilityIdentifier("boardGames.replay")
        .gameConversationToolbar(
            players.participants.coupleID.flatMap {
                .board(kind: players.kind, coupleID: $0, number: model.game.gameNumber)
            }, result: .board(players.kind, model.game))
    }

    // MARK: Board

    private var replay: some View {
        VStack(spacing: PaeoniaSpacing.space16) {
            replayPlayers
                .partnerOverlayRegion(.boardHeader)
            Spacer(minLength: 0)
            boardView(replayBoard)
                .frame(maxWidth: BoardGameMetrics.maxBoard)
                .boardGameFrame(.board)
                .partnerOverlayRegion(.playfield)
            Spacer(minLength: 0)
            if let stake = model.game.stake {
                Text(.boardGamesStakePlayingFor(stake))
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, PaeoniaSpacing.space12)
                    .padding(.vertical, PaeoniaSpacing.space4)
                    .background(.paeoniaSurfaceSecondary, in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius16))
            }
        }
        .boardPartnerLayout()
    }

    @ViewBuilder private var replayPlayers: some View {
        if players.kind == .ludo {
            LudoPlayersRow(
                me: playerInfo(players.meInfo, as: model.me),
                partner: playerInfo(players.partnerInfo, as: model.me.other),
                turn: turn, partnerName: players.partnerName, partnerIsHere: nil
            )
        } else {
            GamePlayersRow(
                me: playerInfo(players.meInfo, as: model.me),
                partner: playerInfo(players.partnerInfo, as: model.me.other),
                turn: turn, partnerName: players.partnerName, partnerIsHere: nil, showsMarks: true
            )
        }
    }

    private func playerInfo(_ player: BoardGamePlayerInfo, as owner: BoardPlayer) -> BoardGamePlayerInfo {
        BoardGamePlayerInfo(name: player.name, photoAssetID: player.photoAssetID, style: styles[owner])
    }

    private var replayBoard: BoardGameReplayBoard<Board> {
        BoardGameReplayBoard(
            board: model.board,
            lastMove: model.lastMove,
            styles: styles,
            me: model.me,
            showsOutcome: model.showsOutcome,
            bloomSeed: "\(players.kind.rawValue):replay:\(model.game.gameNumber)",
            partnerName: players.partnerName
        )
    }

    /// My pieces look like mine whichever player I was in that game.
    private var styles: BoardPieceStyles {
        let mine = players.meInfo.style
        let theirs = players.partnerInfo.style
        return model.me == .one ? BoardPieceStyles(one: mine, two: theirs) : BoardPieceStyles(one: theirs, two: mine)
    }

    private var turn: BoardGameTurnLabel {
        guard let outcome = model.board.outcome else {
            return model.board.next == model.me ? .yourTurn : .partnerTurn
        }
        switch outcome.winner {
        case nil: return .draw
        case .some(model.me): return .youWon
        default: return .partnerWon
        }
    }

    // MARK: Controls

    private var controls: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            HStack(spacing: PaeoniaSpacing.space16) {
                playButton
                Slider(value: stepBinding, in: 0...Double(max(model.moveCount, 1)), step: 1)
                    .tint(.paeoniaAccentPrimary)
                    .disabled(model.moveCount == 0)
                    .accessibilityLabel(Text(.boardGamesReplaySliderA11Y))
                    .accessibilityValue(Text(.boardGamesReplayProgress(model.step, model.moveCount)))
                    .accessibilityIdentifier("boardGames.replay.slider")
            }
            Text(.boardGamesReplayProgress(model.step, model.moveCount))
                .font(PaeoniaTypography.caption)
                .monospacedDigit()
                .foregroundStyle(.paeoniaTextSecondary)
                .accessibilityHidden(true)
        }
    }

    private var stepBinding: Binding<Double> {
        Binding(
            get: { Double(model.step) },
            set: { newValue in
                let step = Int(newValue.rounded())
                if step != model.step {
                    model.scrub(to: step)
                }
            }
        )
    }

    private var playButton: some View {
        Button {
            if model.isPlaying {
                model.pause()
            } else {
                model.play()
            }
        } label: {
            Image(systemName: playIcon)
                .font(.system(size: 20, weight: .semibold))
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
        }
        .buttonStyle(PaeoniaGlassCircleButtonStyle(
            face: 52,
            glass: .regular.tint(Color.paeoniaAccentPrimary.paeoniaShade(.medium))
        ))
        .disabled(model.moveCount == 0)
        .accessibilityLabel(Text(playLabel))
        .accessibilityIdentifier("boardGames.replay.play")
    }

    private var playIcon: String {
        if model.isPlaying { return "pause.fill" }
        return model.isAtEnd ? "arrow.counterclockwise" : "play.fill"
    }

    private var playLabel: LocalizedStringResource {
        if model.isPlaying { return .boardGamesReplayPause }
        return model.isAtEnd ? .boardGamesReplayRestart : .boardGamesReplayPlay
    }
}
