import Foundation
import UIKit

// What the person does: start the game, move, write a stake, play again, invite
// the partner, and draw a mark.
extension BoardGameViewModel {
    /// Creates the couple's game of this kind. Needs a connection.
    func startGame() async {
        guard !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        do {
            let game = try await dependencies.boardGamesGateway.ensureGame(kind)
            if let userID = currentUserID {
                await dependencies.boardGamesCache.saveGame(game, ownerUserID: userID)
            }
            await refresh()
        } catch {
            phase = .unavailable(PaeoniaFailure(error))
        }
    }

    /// Plays a move on the board at once and saves it on this phone. The sync
    /// sends it. A move on top of the partner's live move waits on this phone
    /// until the server has theirs.
    func play(_ move: Int) async {
        guard canPlay, let snapshot, board.isLegal(move) else { return }
        let isFirstMove = displayedMoves.isEmpty
        let stake = isFirstMove ? BoardGameStake.committed(BoardGameStake.clamp(stakeDraft).text) : nil
        let payload = BoardGameMovePayload(
            kind: kind,
            gameID: snapshot.id,
            gameNumber: snapshot.gameNumber,
            expectedVersion: snapshot.version,
            move: move,
            stake: stake,
            ludoColor: pendingColorPick,
            createdAt: dependencies.now()
        )
        localActionRevision += 1
        guard step(move) != nil else { return }
        // A Dots and Boxes box gives the mover another turn.
        if board.outcome == nil, board.next == me {
            extraTurnCount += 1
        }
        hasDisplay = true
        updateScreen()
        if mustHold(snapshot) {
            hold(.move(payload), after: snapshot.moves)
        } else if await !enqueue(.move(payload)) {
            // The move never left the screen, so the board goes back to the game.
            hasDisplay = false
            recompute()
            return
        }
        // After the save or the hold, so the result reads the tallies with this
        // move in them. Their recompute usually stages it first, with the same wait.
        if board.outcome != nil {
            stageOutcome(animated: true, after: lastMoveRemaining)
        }
    }

    /// "Play again": the next game, started by the partner who did not start
    /// this one.
    func rematch() async {
        guard let snapshot, snapshot.isFinished, !isShowingMissedEnding else { return }
        let payload = BoardGameRematchPayload(
            kind: kind,
            gameID: snapshot.id,
            expectedVersion: snapshot.version,
            createdAt: dependencies.now()
        )
        PaeoniaHaptics.gameContinued()
        localActionRevision += 1
        rematchedGameNumber = snapshot.gameNumber + 1
        outcomeTask?.cancel()
        showsOutcome = false
        result = nil
        stakeDraft = ""
        colorDraft = nil
        extraTurnCount = 0
        // The new game shows from its start, not as an ending of the old one.
        hasDisplay = false
        if mustHold(snapshot) {
            hold(.rematch(payload), after: snapshot.moves)
        } else if await !enqueue(.rematch(payload)) {
            // Nothing was saved, so the result and "Play again" come back.
            hasDisplay = true
            showsOutcome = true
            result = makeResult()
        }
    }

    /// "Try again" next to "We couldn't send your move yet".
    func retrySending() async {
        await localChangeSyncHandler?()
        await refresh()
    }

    /// Saves an action on this phone, shows its effect, and nudges the sync to
    /// send it now.
    @discardableResult
    func enqueue(_ action: BoardGamePendingAction) async -> Bool {
        guard let userID = currentUserID, await save([action], ownerUserID: userID) else { return false }
        // Only a saved move goes to the partner. One that failed to save is
        // taken back on this phone.
        sendLive(action)
        await reload()
        nudgeSync()
        return true
    }

    /// An action now would name a version the server does not have yet, or
    /// must stay behind actions that wait for it or are still saving.
    private func mustHold(_ snapshot: BoardGameSnapshot<Board>) -> Bool {
        snapshot.hasUnconfirmedPartnerMove || !held.isEmpty || !savingHeld.isEmpty
    }

    /// Keeps an action on the board, on top of the partner's live move, until
    /// the server has that move (`recompute` queues it then). A move goes to
    /// the partner at once, whose board has the move under it already.
    private func hold(_ action: BoardGamePendingAction, after moves: [Int]) {
        held.append(BoardGameHeldAction(action: action, after: moves))
        sendLive(action)
        recompute()
    }

    /// Saves the actions that were held, then shows the game the queue holds.
    /// Actions held meanwhile follow.
    func sendHeld(ownerUserID: UUID) async {
        let saved = await save(savingHeld, ownerUserID: ownerUserID)
        // A reload that read the queue before the save must not land.
        localActionRevision += 1
        await reload()
        savingHeld = []
        if !saved {
            // The board goes back to the game, as after a move that failed to save.
            hasDisplay = false
        }
        recompute()
        nudgeSync()
    }

    /// Saves actions on this phone in order, and stops at the first that fails.
    /// Returns whether all of them saved.
    private func save(_ actions: [BoardGamePendingAction], ownerUserID: UUID) async -> Bool {
        for action in actions {
            do {
                try await dependencies.pendingOperationStore.enqueue(
                    BoardGamePendingWork.request(
                        for: action,
                        ownerUserID: ownerUserID,
                        operation: dependencies.operationProvider.makeOperation()
                    )
                )
            } catch {
                notice = .couldNotSaveMove
                return false
            }
        }
        return true
    }

    /// Sends a move to the partner's board through the game's relay room.
    private func sendLive(_ action: BoardGamePendingAction) {
        if case let .move(payload) = action {
            moveChannel?.send(BoardGameLiveMove(move: payload))
        }
    }

    private func nudgeSync() {
        if let sync = localChangeSyncHandler {
            Task { await sync() }
        }
    }

    // MARK: - Invite

    /// "Tell [Name] you want to play". One invite every 15 minutes.
    func sendInvite() async {
        now = dependencies.now()
        updatePresence()
        guard invite == .available else { return }
        localInviteSentAt = dependencies.now()
        updatePresence()
        let delivery = await GameInviteDelivery.send(kind, through: dependencies.gateway)
        localInviteSentAt = delivery.localSentAt(optimistic: localInviteSentAt)
        if let failure = delivery.failure {
            notice = .couldNotSendInvite(failure)
        }
        updatePresence()
    }

    // MARK: - Marks

    func openMarkEditor() {
        markEditor = .live(
            savedMark: document.marks?.mine,
            initial: meInfo.style.initial,
            color: meInfo.style.color,
            userID: currentUserID,
            dependencies: dependencies
        )
    }

    // MARK: - Derived screen state

    /// The players' names, photos, colors and marks.
    func updatePeople() {
        let myInitial = BoardPieceStyle.initial(of: participants.currentName)
        let theirInitial = BoardPieceStyle.initial(of: participants.partnerName)
        let colors = currentColors()
        if ludoColors != colors {
            ludoColors = colors
        }
        let mine = BoardPieceStyle(
            color: colors.mine.color,
            mark: markImages.image(for: currentUserID),
            initial: myInitial,
            owner: me
        )
        let theirs = BoardPieceStyle(
            color: colors.partner.color,
            mark: markImages.image(for: partnerUserID),
            initial: theirInitial,
            owner: me.other
        )
        styles = me == .one ? BoardPieceStyles(one: mine, two: theirs) : BoardPieceStyles(one: theirs, two: mine)
        meInfo = BoardGamePlayerInfo(
            name: participants.currentName,
            photoAssetID: participants.currentPhotoAssetID,
            style: mine
        )
        partnerInfo = BoardGamePlayerInfo(
            name: participants.partnerName,
            photoAssetID: participants.partnerPhotoAssetID,
            style: theirs
        )
    }

    /// Whether the partner has this game open, and the invite button.
    func updatePresence() {
        let presence = overview?.presence(for: kind)
        let isHere = PartnerPlace.shared.isHere(in: kind, inGame: presence?.partnerPresent == true)
        partnerStatus = isHere ? .here : .away
        invite = GameInviteState.make(
            lastInviteAt: presence?.lastInviteAt,
            localSentAt: localInviteSentAt,
            partnerIsHere: isHere,
            now: now
        )
    }

    /// The turn line, the stake, the score and the photo, from the board on
    /// screen.
    func updateScreen() {
        guard let snapshot, let userID = currentUserID else { return }
        updatePeople()
        updateColors()
        if let outcome = board.outcome {
            if let winner = outcome.winner {
                turnLabel = winner == me ? .youWon : .partnerWon
            } else {
                turnLabel = .draw
            }
        } else {
            turnLabel = board.next == me ? .yourTurn : .partnerTurn
        }
        if isShowingMissedEnding {
            stakeState = missedEnding?.stake.map { .fixed($0) } ?? .hidden
        } else if snapshot.moves.isEmpty, snapshot.player(for: userID) == .one {
            stakeState = .writable
        } else {
            stakeState = snapshot.stake.map { .fixed($0) } ?? .hidden
        }
        // The capsule keeps the old tally while the board celebrates, so the
        // result panel is the first to count it up.
        let isCelebrating = snapshot.isFinished && result == nil && !isShowingMissedEnding
        if !isCelebrating || score == nil {
            score = Self.score(snapshot, playStyle: overview?.settings?.playStyle ?? .against)
        }
        loadPhoto(isShowingMissedEnding ? missedEnding?.photoMediaAssetID : snapshot.photoMediaAssetID)
        if isShowingMissedEnding, result != nil {
            result = makeResult()
        }
        // After the first read, only a board that shows the whole game counts, so the tap
        // comes after the partner's piece has landed and never for a move still on its way.
        // The first read counts at once, so a move that lands during the opening replay taps.
        let showsCurrentBoard = !isReplaying && !isShowingMissedEnding && displayedMovesMatchGame
        if !attentionCue.hasRead || continuation != nil || showsCurrentBoard {
            attentionCue.update(
                snapshot.attention(userID: userID, startedHere: rematchedGameNumber == snapshot.gameNumber)
                    .including(continuation),
                isActive: isRunning && isActive
            )
        }
    }

    nonisolated static func score(_ snapshot: BoardGameSnapshot<Board>, playStyle: GamePlayStyle) -> BoardGameScore {
        switch playStyle {
        case .against: .against(mine: snapshot.myWins, partner: snapshot.partnerWins)
        case .together: .together(games: snapshot.gamesFinished)
        }
    }

    func updateSummary(_ snapshot: BoardGameSnapshot<Board>, userID: UUID) {
        let me = snapshot.player(for: userID)
        let status: BoardGameHubSummary.Status = if let outcome = snapshot.board.outcome {
            if let winner = outcome.winner {
                winner == me ? .youWon : .partnerWon
            } else {
                .draw
            }
        } else {
            snapshot.board.next == me ? .yourTurn : .partnerTurn
        }
        summary = BoardGameHubSummary(
            status: status,
            score: Self.score(snapshot, playStyle: overview?.settings?.playStyle ?? .against),
            turn: document.state?.game(kind)?.turn(for: userID)
        )
    }

    /// Loads the hidden photo of a Dots and Boxes game. A photo that can't load
    /// leaves plain boxes.
    private func loadPhoto(_ assetID: UUID?) {
        guard assetID != photoAssetID else { return }
        photoAssetID = assetID
        photoTask?.cancel()
        photo = nil
        guard let assetID, let provider = dependencies.memoryPhotos else { return }
        photoTask = Task { [weak self] in
            guard let data = await provider.imageData(for: assetID, context: .init(.boardSelection)),
                  !Task.isCancelled else { return }
            let image = await MemoryImageDecoding.downsample(data, maxPixelSize: 1_200)
            guard let self, !Task.isCancelled, photoAssetID == assetID else { return }
            photo = image
        }
    }
}
