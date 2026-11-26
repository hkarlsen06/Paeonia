import Foundation

// The partner: the heartbeat that says this screen is open, what their phone
// says they are doing, and the invite.
extension ExquisiteCorpseViewModel {
    func makeContinuation() -> GameContinuation? {
        guard phase == .reveal, let figure, let game = state?.game, let userID = currentUserID else { return nil }
        if let next = state?.currentFigure, next.number > figure.number,
           let head = next.part(at: ExquisiteCorpsePartKind.head.rawValue), head.drawerUserID != userID {
            return GameContinuation(id: "figure \(next.id) head sent", status: .drew)
        }
        if figure.startsNextFigure(userID), live?.partnerActivity == .watching,
           game.figureNumber == figure.number + 1, game.partIndex == ExquisiteCorpsePartKind.head.rawValue {
            return GameContinuation(id: "figure \(figure.id) partner waiting", status: .waiting)
        }
        return nil
    }

    // MARK: - Presence

    /// Reads what the partner is doing from the relay room, and from their
    /// heartbeat when the room says nothing, then works out the invite button.
    /// `PartnerGamePlace` says whether they are in the game.
    func updatePresenceState() {
        let shared = overview?.presence(for: .exquisiteCorpse)
        let inRoom = ExquisiteCorpsePartnerPresence(
            live?.partnerActivity ?? .away,
            isHeartbeatFresh: shared?.partnerPresent == true
        )
        partnerPresence = PartnerGamePlace.shared.isHere(in: .exquisiteCorpse, inGame: inRoom.isHere)
            ? (inRoom.isHere ? inRoom : .here) : .away
        invite = GameInviteState.make(
            lastInviteAt: shared?.lastInviteAt,
            localSentAt: localInviteSentAt,
            partnerIsHere: partnerPresence.isHere,
            now: now
        )
        // A partner who starts watching on a connection that was already open
        // missed the strip, because the room only reports a new socket.
        if partnerPresence == .watching, lastPartnerPresence != .watching {
            resendLiveState()
        }
        lastPartnerPresence = partnerPresence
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
        let delivery = await GameInviteDelivery.send(.exquisiteCorpse, through: dependencies.gateway)
        localInviteSentAt = delivery.localSentAt(optimistic: localInviteSentAt)
        if let failure = delivery.failure {
            notice = .couldNotSendInvite(failure)
        }
        recompute()
    }
}
