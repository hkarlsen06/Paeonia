import Foundation
import Observation
import PencilKit

// The partner: the heartbeat that says this screen is open, the invite, and the
// live room.
extension DrawAndGuessViewModel {
    func makeContinuation() -> GameContinuation? {
        guard phase == .reveal, let round else { return nil }
        if let next = state?.currentRound, let partnerNextRound {
            return GameContinuation(
                id: "round \(next.id) \(partnerNextRound == .drawing ? "started" : "drawing sent")",
                status: partnerNextRound == .drawing ? .drawing : .sentDrawing
            )
        }
        if isPartnerWaitingForMe {
            return GameContinuation(id: "round \(round.id) partner waiting", status: .waiting)
        }
        return nil
    }

    // MARK: - Presence

    /// The live room says what the partner's screen shows. `PartnerPlace` says whether they are in
    /// the game.
    func updatePresenceState() {
        let activity = live?.partnerActivity ?? .away
        let inGame = activity != .away || state?.partnerPresent == true
        partnerPresence = if !PartnerPlace.shared.isHere(in: .drawAndGuess, inGame: inGame) {
            .away
        } else {
            switch activity {
            case .drawing: .drawing
            case .watching: .watching
            case .choosing: .choosing
            case .result: .result
            case .present, .away: .here
            }
        }
        invite = GameInviteState.make(
            lastInviteAt: state?.lastInviteAt,
            localSentAt: localInviteSentAt,
            partnerIsHere: partnerPresence.isHere,
            now: now
        )
    }

    // MARK: - Invite

    /// "Tell [Name] you want to play". One invite every 15 minutes.
    func sendInvite() async {
        // The button may have come back since the last tick.
        now = dependencies.now()
        updatePresenceState()
        guard invite == .available else { return }
        let sentAt = dependencies.now()
        localInviteSentAt = sentAt
        recompute()
        let delivery = await GameInviteDelivery.send(.drawAndGuess, through: dependencies.gateway)
        localInviteSentAt = delivery.localSentAt(optimistic: localInviteSentAt)
        if let failure = delivery.failure {
            notice = .couldNotSendInvite(failure)
        }
        recompute()
    }

    // MARK: - Live room

    func attach(_ room: WidgetLiveDrawing) {
        room.applyRemoteDrawing = { _ in }
        room.savedStrokeKeys = { [] }
        room.setAsideDrawing = { _ in }
        room.currentDrawing = { [weak self] in self?.board.drawing ?? PKDrawing() }
        room.onPartnerArrived = { [weak self] in self?.resendGuessScreen() }
        let channel = GameLiveChannel<DrawAndGuessLiveMessage>(connection: room.connection)
        channel.onMessage = { [weak self] message in
            switch message {
            case let .guessScreen(screen): self?.receiveGuessScreen(screen)
            case let .reaction(round, reaction): self?.receiveLiveReaction(reaction, roundID: round)
            }
        }
        liveGuessChannel = channel
        live = room
    }

    /// The drawer's canvas appeared. Connects it to the live room.
    func canvasReady(_ canvasView: PKCanvasView) {
        board.bindCanvasView(canvasView)
        live?.attach(to: canvasView)
    }

    func startLive() {
        guard let live else { return }
        live.start(drawing: board.drawing)
        liveObservationTask?.cancel()
        liveObservationTask = Task { [weak self] in
            let activity = Observations { (live.partnerActivity, live.hasPartnerStrokes) }
            for await _ in activity {
                guard !Task.isCancelled, let self else { return }
                recompute()
            }
        }
    }

    func stopLive() {
        clearLiveReactions()
        liveObservationTask?.cancel()
        liveObservationTask = nil
        live?.stop()
    }

    var isPartnerDrawingLive: Bool {
        live?.partnerActivity == .drawing
    }

    /// This phone shows a result and picks the next word, and the partner's
    /// phone is in the room on a screen with nothing to do, so it waits for this one.
    var isPartnerWaitingForMe: Bool {
        phase == .reveal && isNextTurnMine && live?.partnerActivity == .present
    }

    /// This phone shows a result, and the partner picks the next word. The
    /// result screen says so until "Watch [Name] draw" takes over.
    var isPartnerChoosingNextWord: Bool {
        phase == .reveal && !isNextTurnMine && partnerNextRound == nil && partnerPresence == .choosing
    }

    /// Tells the partner's phone what this screen is doing.
    func syncLiveRole() {
        guard let live, let userID = currentUserID else { return }
        let isDrawerOfUnfinishedRound = round.map { $0.isDrawer(userID) && !$0.isFinished } ?? false
        live.switchRole(to: DrawAndGuessPhase.liveRole(
            phase: phase,
            isDrawerOfUnfinishedRound: isDrawerOfUnfinishedRound
        ))
    }

    /// Whether the shown round's finished drawing still waits on this phone. Once the server has
    /// it, a write whose answer got lost no longer counts. After "Keep drawing" the server's copy
    /// is the old one.
    var drawingSendState: GameSendState {
        guard let round, pending.drawings.contains(where: { $0.roundID == round.id }),
              round.drawingMediaAssetID == nil || pending.hasReopen(roundID: round.id)
        else { return .nothingWaiting }
        return sendState
    }

    /// What the drawer's result screen says about the sent drawing.
    var sentStatus: DrawAndGuessSentStatus {
        .make(
            partner: partnerPresence,
            guesserFirstSeenAt: round?.guesserFirstSeenAt,
            isPartnerWatchingLive: live?.hasSentCanvasToPartner == true,
            isWaitingToSend: drawingSendState.isWaiting
        )
    }

    /// This phone looks at an old result, and the partner already draws the next
    /// round or has sent it. The result screen then offers to go to it.
    func updatePartnerNextRound() {
        guard phase == .reveal, let userID = currentUserID,
              let current = state?.currentRound, current.id != round?.id,
              current.drawerUserID != userID
        else {
            partnerNextRound = nil
            return
        }
        partnerNextRound = switch current.state {
        case .drawing: .drawing
        case .guessing: .sent
        case .solved, .missed: nil
        }
    }
}

/// Where the partner is in the round after the one on this phone's result screen.
enum DrawAndGuessPartnerNextRound: Equatable {
    /// "Watch [Name] draw".
    case drawing
    /// "See what [Name] drew".
    case sent
}
