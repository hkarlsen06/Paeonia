import SwiftUI

/// The Games tab: the hub, and over it the first-time steps when a game opens
/// for the first time. A banner shows problems.
struct GamesRootView: View {
    @Bindable var viewModel: GamesViewModel
    @Binding var path: [GamesDestination]
    let tabBarVisibility: Visibility

    @Environment(PaeoniaBannerCenter.self) private var bannerCenter

    var body: some View {
        NavigationStack(path: $path) {
            ZStack { content }
                .animation(PaeoniaMotion.stateChange, value: viewModel.screen)
                .analyticsScreen("games")
                .paeoniaTabBackdrop()
                .toolbarVisibility(tabBarVisibility, for: .tabBar)
                .navigationDestination(for: GamesDestination.self) { destination in
                    viewModel.screen(for: destination)
                        .gameChatScreen(kind: destination.gameKind)
                        .analyticsScreen(destination.analyticsName)
                }
        }
        .dismissesKeyboardOnPush(path)
        .onChange(of: viewModel.notice) { _, notice in
            guard let notice else { return }
            bannerCenter.show(notice.banner)
            viewModel.clearNotice()
        }
        .sheet(isPresented: isShowingIntro) {
            GamesIntroSheet(viewModel: viewModel)
                .analyticsScreen("games_intro")
        }
        // The hub, Home and notifications open screens through the view model, so
        // the first game can show the first-time steps before it.
        .onChange(of: viewModel.destinationToOpen, initial: true) { _, destination in
            guard let destination else { return }
            path = [destination]
            viewModel.destinationToOpen = nil
        }
        .onChange(of: path.isEmpty, initial: true) { _, isEmpty in
            // Loads the sounds while the game slides in, so its first sound is on time.
            if !isEmpty { GameSoundPlayer.shared.prepare() }
        }
    }

    private var isShowingIntro: Binding<Bool> {
        Binding(
            get: { viewModel.introStep != nil },
            set: { isPresented in
                if !isPresented {
                    viewModel.introDismissed()
                }
            }
        )
    }

    /// Opens a screen from the hub. A second tap while it opens does nothing.
    private func open(_ destination: GamesDestination) {
        guard path.isEmpty else { return }
        viewModel.open(destination)
    }

    @ViewBuilder
    private var content: some View {
        switch viewModel.screen {
        case .loading:
            GamesHubPlaceholder()
                .navigationTitle(Text(.mainTabGames))
                .navigationBarTitleDisplayMode(.inline)
        case .unavailable(let failure):
            unavailable(failure)
        case .hub:
            GamesHubView(viewModel: viewModel, isShowingGame: !path.isEmpty, open: open)
        }
    }

    /// Centered, and it scrolls when large text makes it taller than the screen.
    private func unavailable(_ failure: PaeoniaFailure) -> some View {
        PaeoniaScreenScroll {
            PaeoniaLoadFailureView(
                failure: failure,
                offlineTitle: .gamesUnavailableTitle,
                offlineMessage: .gamesUnavailableMessage,
                failedMessage: .gamesUnavailableFailedMessage
            ) {
                Button {
                    Task { await viewModel.refresh() }
                } label: {
                    Text(.commonTryAgain)
                }
                .buttonStyle(PaeoniaSecondaryButtonStyle())
                .frame(maxWidth: PaeoniaSpacing.focusedContentWidth)
            }
            .contentMargins(for: .container, edges: .horizontal)
        }
        .navigationTitle(Text(.mainTabGames))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct GamesHubPlaceholder: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        PaeoniaWindowLayout { wide in
            PaeoniaLoadingState {
                VStack(alignment: .leading, spacing: PaeoniaSpacing.sectionSpacing) {
                    section(compact: false, wide: wide)
                    section(compact: true, wide: wide)
                }
                .contentMargins(for: .container, edges: .horizontal)
                .padding(.top, PaeoniaSpacing.space16)
                .paeoniaReadableWidth(wide ? PaeoniaSpacing.wideContentWidth : PaeoniaSpacing.readableContentWidth)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
                .clipped()
            }
        }
    }

    private func section(compact: Bool, wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            PaeoniaSkeletonLine(width: compact ? 124 : 96, height: PaeoniaSpacing.space20)
                .paeoniaLabelInset()
            if compact {
                let grid = GamesHubView.compactGrid(for: dynamicTypeSize)
                grid {
                    ForEach(0..<(wide ? 8 : 4), id: \.self) { _ in card(compact: true) }
                }
            } else {
                HStack(spacing: PaeoniaSpacing.sectionSpacing) {
                    card(compact: false)
                    if wide { card(compact: false) }
                }
            }
        }
    }

    private func card(compact: Bool) -> some View {
        let scene: PaeoniaIllustratedCardLayout.Scene = compact ? .full : .hubBanner
        return VStack(spacing: PaeoniaSpacing.space12) {
            Color.clear.aspectRatio(1 / scene.share, contentMode: .fit)
            PaeoniaSkeletonLine(width: compact ? 100 : 160, height: PaeoniaSpacing.space20)
            PaeoniaSkeletonLine(width: compact ? 80 : 120)
            if !compact {
                PaeoniaSkeletonLine(width: .infinity, height: PaeoniaSpacing.buttonHeight)
                    .padding(.horizontal, PaeoniaSpacing.space20)
            }
        }
        .padding(.bottom, PaeoniaSpacing.space20)
        .paeoniaTileSurface()
    }
}

extension GamesDestination {
    /// The game the screen belongs to, whose chat opens over it.
    var gameKind: GameKind {
        switch self {
        case let .game(kind), let .boardGameHistory(kind), let .boardGameReplay(kind, _): kind
        case .drawAndGuessHistory, .drawAndGuessHistoryDetail: .drawAndGuess
        case .storyChainHistory, .storyChainHistoryDetail: .storyChain
        case .mindMeldHistory, .mindMeldHistoryDetail: .mindMeld
        case .consensioHistory, .consensioHistoryDetail: .consensio
        case .guessMySpotHistory: .guessMySpot
        case .exquisiteCorpseHistory, .exquisiteCorpseHistoryDetail: .exquisiteCorpse
        }
    }

    /// The screen's name in usage statistics, such as `game_ludo`.
    var analyticsName: String {
        switch self {
        case let .game(kind): "game_\(kind.rawValue)"
        case .drawAndGuessHistory: "draw_and_guess_history"
        case .drawAndGuessHistoryDetail: "draw_and_guess_history_detail"
        case .storyChainHistory: "story_chain_history"
        case .storyChainHistoryDetail: "story_chain_history_detail"
        case .mindMeldHistory: "mind_meld_history"
        case .mindMeldHistoryDetail: "mind_meld_history_detail"
        case .consensioHistory: "consensio_history"
        case .consensioHistoryDetail: "consensio_history_detail"
        case .guessMySpotHistory: "guess_my_spot_history"
        case .exquisiteCorpseHistory: "exquisite_corpse_history"
        case .exquisiteCorpseHistoryDetail: "exquisite_corpse_history_detail"
        case let .boardGameHistory(kind): "\(kind.rawValue)_history"
        case let .boardGameReplay(kind, _): "\(kind.rawValue)_replay"
        }
    }
}
