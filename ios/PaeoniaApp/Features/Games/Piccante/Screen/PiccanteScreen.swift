import SwiftUI

struct PiccanteScreen: View {
    @Bindable var viewModel: PiccanteViewModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.threadChatContext) private var chatContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(PaeoniaBannerCenter.self) private var banners
    @AccessibilityPresentation(.controls) private var showsControls
    @State private var tutorial = false
    @State private var boardControls = false
    @AccessibilityFocusState private var isSniffFocused: Bool

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                content(availableHeight: max(0, proxy.size.height - PaeoniaSpacing.space20 * 2))
                    .paeoniaReadableWidth(in: proxy)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .partnerOverlayScrollContent(columnWidth: PaeoniaSpacing.readableContentWidth)
            .scrollDismissesKeyboard(.interactively)
        }
            .paeoniaScreenBackground(.paeoniaBackgroundSecondary)
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .preferredColorScheme(.dark)
            .toolbar {
                if let score = viewModel.visibleScore, !dynamicTypeSize.isAccessibilitySize {
                    ToolbarItem(placement: .topBarTrailing) { scoreControl(score).partnerOverlayRegion(.title) }
                        .sharedBackgroundVisibility(.hidden)
                }
                GameToolbarActions(kind: .piccante) { GameMenu(history: nil, showTutorial: { tutorial = true }) }
            }
            .gameToolbarShowsInfo(viewModel.visibleScore != nil && !dynamicTypeSize.isAccessibilitySize)
            .gameMenuInvite(
                invite: viewModel.invite, partnerName: viewModel.partnerName, send: { await viewModel.sendInvite() },
                identifier: "piccante.invite"
            )
            .gameMenuInviteHost()
            .gameTutorial(GameTutorial(kind: .piccante, partnerName: viewModel.partnerName), isPresented: $tutorial)
            .gameLiveReactions(viewModel.reactions)
            .sheet(isPresented: $boardControls) { nativeControls }
            .task {
                viewModel.reduceMotion = reduceMotion
                await viewModel.start()
            }
            .onDisappear { viewModel.stop(markResultSeen: !chatContext.preservesGamePresentation(.piccante)) }
            .onChange(of: reduceMotion) { _, value in viewModel.setReduceMotion(value) }
            .onChange(of: scenePhase) { _, value in
                if value != .inactive { viewModel.scenePhaseChanged(value == .active) }
            }
            .onChange(of: viewModel.notice) { _, notice in
                if let notice {
                    banners.show(notice.banner)
                    viewModel.notice = nil
                }
            }
    }
}

extension PiccanteScreen {
    fileprivate func content(availableHeight: CGFloat) -> some View {
        let centers = viewModel.game == nil || viewModel.game?.phase == .choosing
        return VStack(spacing: PaeoniaSpacing.space16) {
            if let game = viewModel.game {
                gameContent(game)
            } else if let failure = viewModel.failure {
                PaeoniaLoadFailureView(
                    failure: failure, offlineMessage: .piccanteOffline, failedMessage: .piccanteFailed
                ) {
                    Button {
                        Task { await viewModel.refresh() }
                    } label: {
                        Text(.commonTryAgain)
                    }
                    .buttonStyle(PaeoniaSecondaryButtonStyle())
                }
            } else {
                GameLoadingIndicator()
                    .accessibilityLabel(Text(.piccanteLoading))
            }
        }
        // A vertical ScrollView asks for the ideal height. Offer the finished game
        // the viewport and let the square yield to the controls in this same pass.
        .frame(minHeight: centers ? availableHeight : nil, idealHeight: fitsResult ? availableHeight : nil)
        .animation(reduceMotion ? nil : PaeoniaMotion.meaningfulMoment, value: fitsResult)
        // The inner animation wins when both change, so the game arriving is a plain crossfade.
        .animation(PaeoniaMotion.stateChange, value: loadStage)
        .animation(reduceMotion ? PaeoniaMotion.buttonPress : PaeoniaMotion.meaningfulMoment, value: phaseIdentity)
        .padding(.vertical, PaeoniaSpacing.space20)
    }

    @ViewBuilder fileprivate func gameContent(_ game: RemotePiccanteGame) -> some View {
        if let score = viewModel.visibleScore, dynamicTypeSize.isAccessibilitySize {
            scoreControl(score).frame(maxWidth: .infinity, alignment: .leading)
        }
        players.fixedSize(horizontal: false, vertical: true)
        ZStack(alignment: .top) {
            phaseContent(game)
                .id(phaseIdentity)
                .transition(.paeoniaPhase(reduceMotion: reduceMotion))
        }
    }

    @ViewBuilder private func phaseContent(_ game: RemotePiccanteGame) -> some View {
        if game.phase == .choosing {
            VStack(spacing: PaeoniaSpacing.space16) {
                status
                chooseSize
                    .partnerOverlayRegion(.avoid)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxHeight: .infinity)
            // The sizes go while the choice saves. The box glides to the new center.
            .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: viewModel.canAct)
        } else {
            VStack(spacing: PaeoniaSpacing.space16) {
                status
                box(game)
                    .frame(maxWidth: 480, minHeight: fitsResult ? 160 : nil)
                    .layoutPriority(-1)
                    .partnerOverlayRegion(.playfield)
                controls(game)
                    .fixedSize(horizontal: false, vertical: true)
                    .partnerOverlayRegion(.avoid)
                    // A turn, a sniff or a failed send adds or removes a control. The rest glide to make room.
                    .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: game)
                    .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: viewModel.heldTile)
                    .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: viewModel.sendState.isFailing)
            }
        }
    }

    /// Make room for the note before replaying the last bite, so the chocolate
    /// stays put during the reveal. At accessibility sizes the column scrolls.
    private var fitsResult: Bool {
        viewModel.game?.phase == .finished && !dynamicTypeSize.isAccessibilitySize
    }

    /// The spinner, the failure or the game. Moving between them is a crossfade.
    private var loadStage: String {
        viewModel.game != nil ? "game" : viewModel.failure != nil ? "failure" : "loading"
    }

    /// A new game, and the box once it is chosen, get the phase transition the other games use.
    private var phaseIdentity: String? {
        viewModel.game.map { "\($0.gameNumber)-\($0.phase == .choosing ? "choosing" : "box")" }
    }

    private var status: some View {
        let isHeadline = viewModel.game?.phase == .choosing || viewModel.game?.phase == .finished
        return Text(viewModel.status)
            .font(isHeadline ? PaeoniaTypography.collectionHeroTitle : PaeoniaTypography.collectionTitle)
            .foregroundStyle(.paeoniaTextPrimary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("piccante.status")
    }

    @ViewBuilder fileprivate func scoreControl(_ score: BoardGameScore) -> some View {
        if chatContext.isAvailable, let open = chatContext.openGameChat {
            Button {
                SwipeLessons[.gameChat].openedWithButton(peeksCanShow: !reduceMotion)
                open(.piccante, nil, nil)
            } label: {
                BoardGameScoreCapsule(score: score, me: viewModel.meInfo, partner: viewModel.partnerInfo)
                    .paeoniaTapTarget()
            }
            .buttonStyle(.paeoniaPressableCard)
            .accessibilityHint(Text(.gamesConversationOpen))
            .accessibilityIdentifier("piccante.history.open")
        } else {
            BoardGameScoreCapsule(score: score, me: viewModel.meInfo, partner: viewModel.partnerInfo)
        }
    }

    private var players: some View {
        GamePlayersRow(
            me: viewModel.meInfo, partner: viewModel.partnerInfo, turn: viewModel.turnLabel,
            partnerName: viewModel.partnerName, partnerIsHere: viewModel.partnerHere)
    }
    private var chooseSize: some View {
        VStack(spacing: PaeoniaSpacing.space16) {
            Image(.gameHubPiccanteBox).resizable().accessibilityHidden(true)
                .scaledToFit().frame(maxHeight: 220)
            if viewModel.canAct {
                PiccanteSizeChoices { size in
                    PaeoniaHaptics.gameContinued()
                    Task { await viewModel.act(.choose, size: size) }
                }
            }
        }
    }
    private func box(_ game: RemotePiccanteGame) -> PiccanteBox {
        PiccanteBox(
            game: game, shownBites: viewModel.shownBites, revealsChilis: viewModel.revealSettled,
            selected: viewModel.selected, partnerSelected: viewModel.partnerSelected,
            pendingTile: viewModel.heldTile,
            player: { $0 == viewModel.userID ? viewModel.meInfo : viewModel.partnerInfo },
            select: { viewModel.select($0) }, canSelect: viewModel.canAct,
            revealsBurn: viewModel.burnRevealed,
            burnShake: viewModel.burnShake, currentUserID: viewModel.userID)
    }
    @ViewBuilder private func controls(_ game: RemotePiccanteGame) -> some View {
        VStack(spacing: PaeoniaSpacing.space16) {
            if game.phase == .hiding && viewModel.isMyTurn { hidingControls }
            if game.phase == .biting { bitingControls(game) }
            if game.phase == .finished {
                resultControls(game)
                    .opacity(viewModel.noteRevealed ? 1 : 0)
                    .allowsHitTesting(viewModel.noteRevealed)
                    .accessibilityHidden(!viewModel.noteRevealed)
            }
            if showsControls {
                Button {
                    boardControls = true
                } label: {
                    Text(.piccanteBoardControls)
                }
                .buttonStyle(PaeoniaQuietButtonStyle())
                .accessibilityIdentifier("piccante.controls.open")
            }
            if viewModel.sendState.isFailing {
                Text(.piccanteSendFailed).foregroundStyle(.paeoniaTextSecondary)
                Button {
                    Task { await viewModel.retry() }
                } label: {
                    Text(.commonTryAgain)
                }
                .buttonStyle(PaeoniaSecondaryButtonStyle())
            }
        }
        .multilineTextAlignment(.center)
    }
    private var hidingControls: some View {
        Group {
            Text(.piccanteHideHint).font(PaeoniaTypography.body).foregroundStyle(.paeoniaTextSecondary)
            noteField
            if viewModel.note.unicodeScalars.count >= 50 {
                noteCount
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            Button {
                Task { await viewModel.act(.hide) }
            } label: {
                Text(.piccanteHideAction)
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: viewModel.isSaving))
            .disabled(viewModel.selected == nil || !PiccanteRules.validNote(viewModel.note) || viewModel.isSaving)
            .accessibilityIdentifier("piccante.hide")
        }
    }
    private var noteField: some View {
        TextField(paeoniaPrompt: .piccanteNotePlaceholder(viewModel.partnerName), text: $viewModel.note)
            .textFieldStyle(.plain)
            .font(PaeoniaTypography.body)
            .foregroundStyle(PiccanteNoteColors.ink)
            .tint(PiccanteNoteColors.ink)
            .multilineTextAlignment(.leading)
            .padding(PaeoniaSpacing.space16)
            .background(PiccanteNoteColors.paper, in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius12))
            .submitLabel(.done)
            .accessibilityIdentifier("piccante.note")
            // Capped here rather than in the view model, so SwiftUI sees the change and writes
            // the capped text back into the field instead of showing what was typed past it.
            .onChange(of: viewModel.note) { _, note in
                let capped = PiccanteRules.cappedNote(note)
                if capped != note { viewModel.note = capped }
            }
    }
    private var noteCount: some View {
        Text(verbatim: "\(viewModel.note.unicodeScalars.count)/60")
            .paeoniaRollingNumber(Double(viewModel.note.unicodeScalars.count))
    }
    @ViewBuilder private func bitingControls(_ game: RemotePiccanteGame) -> some View {
        if viewModel.isMyTurn && viewModel.heldTile == nil {
            PiccanteTurnButtons(viewModel: viewModel, game: game)
        }
        if let sniff = viewModel.shownSniff {
            PiccanteSniffResultCard(sniff: sniff, partnerName: viewModel.partnerName)
                .transition(reduceMotion ? .opacity : .scale(scale: 0.9).combined(with: .opacity))
        }
        GameLiveReactionButtons(isAvailable: viewModel.partnerHere, identifierPrefix: "piccante", send: viewModel.react)
    }
    @ViewBuilder private func resultControls(_ game: RemotePiccanteGame) -> some View {
        PiccanteResultNotes(game: game, userID: viewModel.userID, partnerName: viewModel.partnerName)
        if viewModel.state?.game?.gameNumber != game.gameNumber {
            Button {
                PaeoniaHaptics.gameContinued()
                Task { await viewModel.continueResult() }
            } label: {
                Text(.piccanteContinue)
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle())
        } else {
            Button {
                PaeoniaHaptics.gameContinued()
                Task { await viewModel.act(.rematch) }
            } label: {
                Text(.piccantePlayAgain)
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: viewModel.isSaving))
            .disabled(viewModel.isSaving)
            .accessibilityIdentifier("piccante.rematch")
        }
        GamePlaySomethingElseButton()
    }
}

extension PiccanteScreen {
    private var nativeControlList: some View {
        List {
            Group {
                if let game = viewModel.game {
                    ForEach(0..<((game.size ?? 3) * (game.size ?? 3)), id: \.self) { tile in
                        nativeTileButton(tile, in: game)
                    }
                    if game.phase == .hiding && viewModel.isMyTurn { hidingControls }
                    if game.phase == .biting { nativeBiteButtons }
                }
            }
            .listRowBackground(Color.paeoniaSurfacePrimary)
        }
    }
    @ViewBuilder private func nativeTileButton(_ tile: Int, in game: RemotePiccanteGame) -> some View {
        Button {
            viewModel.select(tile)
        } label: {
            HStack(spacing: PaeoniaSpacing.space12) {
                Text(verbatim: box(game).label(tile))
                    .monospacedDigit()
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if viewModel.selected == tile {
                    Spacer(minLength: 0)
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.paeoniaAccentPrimary)
                        .accessibilityHidden(true)
                }
            }
        }
        .disabled(!viewModel.canAct || game.bites.contains { $0.tile == tile })
        .accessibilityAddTraits(viewModel.selected == tile ? .isSelected : [])
        .accessibilityIdentifier("piccante.controls.tile.\(tile)")
    }
    @ViewBuilder private var nativeBiteButtons: some View {
        Button {
            Task {
                await viewModel.act(.bite)
                boardControls = false
            }
        } label: {
            Text(.piccanteBiteAction)
        }
        .disabled(viewModel.selected == nil || !viewModel.canAct)
        if viewModel.game?.mySniff == nil {
            PiccanteSniffButton(viewModel: viewModel, inList: true)
        } else if let sniff = viewModel.shownSniff {
            PiccanteSniffResultCard(sniff: sniff, partnerName: viewModel.partnerName)
                .accessibilityFocused($isSniffFocused)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .transition(.opacity)
        }
    }
    private var nativeControls: some View {
        NavigationStack {
            nativeControlList
                .paeoniaGroupedList()
                .navigationTitle(Text(.piccanteBoardControls))
                .onChange(of: viewModel.shownSniff != nil) { _, shown in
                    if shown, ScreenAnnouncement.mayMoveFocus { isSniffFocused = true }
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        PaeoniaToolbarClose { boardControls = false }
                    }
                }
        }
        .preferredColorScheme(.dark)
        .paeoniaBanner(banners)
    }
}
