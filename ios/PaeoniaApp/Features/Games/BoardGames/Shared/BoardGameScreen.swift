import SwiftUI

/// A button a game puts under its board.
struct BoardGameScreenAction {
    enum State {
        /// Invisible, but it keeps its space so the board doesn't move when
        /// the button comes back.
        case hidden
        case disabled
        case enabled
    }

    let title: LocalizedStringResource
    let state: State
    let identifier: String
    let perform: () -> Void
}

/// A board game screen: the shared shell around one game's board. It holds no
/// game rules. `BoardGameViewModel` decides what shows, and the board calls its
/// `play`.
struct BoardGameScreen<Board: BoardGameRules, BoardContent: View>: View {
    @Bindable var viewModel: BoardGameViewModel<Board>
    /// A game's own line in the status row, such as Ludo's "Roll again". While
    /// there is one, it shows instead of whose turn it is or "Another turn".
    var hint: LocalizedStringResource?
    /// The board draws over the whole screen and the rows float over it, as Ludo's
    /// does. It fits itself in a space the rows never change, read from `boardFitHeight`.
    var boardBleeds = false
    /// Ludo waits for its first rendered frame before showing the throw hint and color choices.
    var boardIsReady: Binding<Bool> = .constant(true)
    /// "Past games" of this game. The menu and the score open it.
    var history: GameHistoryLink?
    /// A game's own button under the board, such as Ultimate Tic-Tac-Toe's
    /// "Lock in". It shows while there is no result and no move waiting to send.
    var action: BoardGameScreenAction?
    /// The game's board, built from the view model's board state.
    @ViewBuilder let board: () -> BoardContent

    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.threadChatContext) private var chatContext
    @State private var showsTutorial = false

    var body: some View {
        content
            .animation(PaeoniaMotion.stateChange, value: viewModel.phase)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .paeoniaScreenBackground(.paeoniaBackgroundSecondary)
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.paeoniaBackgroundSecondary, for: .navigationBar)
            // A board that bleeds shows its scene under the bar too.
            .toolbarBackgroundVisibility(boardBleeds ? .hidden : .automatic, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar { toolbarItems }
            // A board that bleeds has room for the invite under it. The others keep it in the menu.
            .gameMenuInvite(
                invite: boardBleeds ? .hidden : invite,
                partnerName: viewModel.partnerName,
                send: viewModel.sendInvite,
                identifier: "boardGames.invite"
            )
            .gameMenuInviteHost()
            .boardGameScoreToolbar(
                score: viewModel.score,
                me: viewModel.meInfo,
                partner: viewModel.partnerInfo,
                history: history?.destination
            )
            .preferredColorScheme(.dark)
            .task {
                // The initial cache read can start a replay before the scene has appeared.
                viewModel.isWaitingForBoard = !boardIsReady.wrappedValue
                await viewModel.start(prefersReducedMotion: reduceMotion)
            }
            .onChange(of: reduceMotion) { _, newValue in
                viewModel.prefersReducedMotion = newValue
                if newValue { viewModel.skipToEnd() }
            }
            .onDisappear {
                viewModel.stop(preservingPresentation: chatContext.preservesGamePresentation(viewModel.kind))
            }
            .onChange(of: scenePhase) { _, phase in
                // Control Center, a system alert or the app switcher only make the app inactive. Keep the game live.
                guard phase != .inactive else { return }
                viewModel.scenePhaseChanged(isActive: phase == .active)
            }
            .onChange(of: viewModel.notice, initial: true) { _, notice in
                guard let notice else { return }
                bannerCenter.show(notice.banner)
                viewModel.notice = nil
            }
            .onChange(of: viewModel.partnerStatus) { _, status in
                if status == .here {
                    PaeoniaHaptics.partnerDrawingReceived()
                }
            }
            .sheet(isPresented: isEditingMark) {
                if let model = viewModel.markEditor {
                    BoardMarkEditorView(color: viewModel.meInfo.style.color, model: model)
                        .analyticsScreen("mark_editor")
                }
            }
            .gameTutorial(tutorial, isPresented: $showsTutorial)
    }

    @ViewBuilder
    private var content: some View {
        switch viewModel.phase {
        case .loading:
            GameLoadingIndicator()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .unavailable(let failure):
            PaeoniaScreenScroll {
                PaeoniaLoadFailureView(
                    failure: failure,
                    offlineMessage: .boardGamesUnavailableMessage,
                    failedMessage: .boardGamesUnavailableFailedMessage
                ) {
                    Button {
                        Task { await viewModel.startGame() }
                    } label: {
                        Text(.commonTryAgain)
                    }
                    .buttonStyle(PaeoniaSecondaryButtonStyle(isLoading: viewModel.isStarting))
                    .disabled(viewModel.isStarting)
                }
                .contentMargins(for: .container, edges: .horizontal)
            }
        case .game:
            BoardGameScreenLayout(
                content: shellContent,
                stakeDraft: $viewModel.stakeDraft,
                boardBleeds: boardBleeds,
                boardIsReady: boardIsReady.wrappedValue,
                onPickColor: viewModel.pickColor
            ) {
                // A tap while moves replay or the outcome plays jumps to the end. It
                // is a shortcut for sighted people, since VoiceOver reads the board
                // as it is, so the board gets no button trait.
                // swiftlint:disable:next accessibility_trait_for_button
                board()
                    .simultaneousGesture(
                        TapGesture().onEnded { viewModel.skipToEnd() },
                        isEnabled: boardIsReady.wrappedValue
                    )
            } bottom: {
                bottom
            }
        }
    }

    private var shellContent: BoardGameShellContent {
        BoardGameShellContent(
            me: viewModel.meInfo,
            partner: viewModel.partnerInfo,
            turn: viewModel.turnLabel,
            stake: viewModel.stakeState,
            partnerStatus: viewModel.partnerStatus,
            extraTurnCount: viewModel.extraTurnCount,
            score: viewModel.score,
            hint: hint,
            colorChoice: viewModel.colorChoice,
            history: history?.destination,
            result: viewModel.result
        )
    }

    /// The result, the line about a move waiting on this phone, the game's own
    /// button, or the invite.
    @ViewBuilder
    private var bottom: some View {
        if let result = viewModel.result {
            BoardGameResultPanel(content: result, partner: viewModel.partnerInfo) {
                if result.isMissedEnding {
                    viewModel.continueAfterMissedEnding()
                } else {
                    Task { await viewModel.rematch() }
                }
            }
        } else if viewModel.sendState.isHeldOnPhone {
            BoardGameOfflineLine(isFailing: viewModel.sendState.isFailing) {
                Task { await viewModel.retrySending() }
            }
        } else if let action {
            Button(action: action.perform) {
                Text(action.title)
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle())
            .disabled(action.state != .enabled)
            .opacity(action.state == .hidden ? 0 : 1)
            .accessibilityHidden(action.state == .hidden)
            .animation(PaeoniaMotion.stateChange, value: action.state)
            .accessibilityIdentifier(action.identifier)
        } else if boardBleeds, invite != .hidden {
            GameInviteButton(
                invite: invite,
                partnerName: viewModel.partnerName,
                send: viewModel.sendInvite,
                identifier: "boardGames.invite"
            )
        }
    }

    /// The invite, while the partner has the turn and the game is not over.
    private var invite: GameInviteState {
        !viewModel.canPlay && viewModel.board.outcome == nil ? viewModel.invite : .hidden
    }

    private var tutorial: GameTutorial? {
        GameTutorial(kind: viewModel.kind, partnerName: viewModel.partnerName)
    }

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        GameToolbarActions(kind: viewModel.kind) {
            GameMenu(
                history: history,
                editMark: viewModel.openMarkEditor,
                showTutorial: tutorial == nil ? nil : { showsTutorial = true }
            )
        }
    }

    private var isEditingMark: Binding<Bool> {
        Binding(
            get: { viewModel.markEditor != nil },
            set: { isPresented in
                if !isPresented {
                    viewModel.markEditor = nil
                }
            }
        )
    }
}
