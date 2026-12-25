import Foundation

/// The quiet screen, and the offer of it on a call that went quiet. `docs/features/calling.md` has the decisions.
///
/// It never touches the microphone, whose only way on or off is `setMuted` and the system's own controls. Nothing here
/// goes to the partner's phone, a log or the call's quality report, so nobody learns that it was used.
extension CallEngine {
    func setQuietScreen(_ isOn: Bool) {
        guard let run, !run.isFinished, let session = center?.session, session.phase.isUnderWay,
              !isOn || session.mayGoQuiet, center?.session?.quiet.set(isOn) == true
        else { return }
        followQuiet(in: run)
    }

    /// Something on the call changed: a microphone, a camera, a shared screen, sleep mode or the connection. A picture
    /// or sleep mode brings the ordinary screen back. Then the call may offer the quiet screen.
    func followQuiet(in run: CallRun) {
        guard run === self.run, let session = center?.session else { return }
        if session.showsQuiet, session.hasPicture || session.sleep.isOn {
            _ = center?.session?.quiet.set(false)
        }
        followQuietOffer(in: run)
    }

    /// Offers the quiet screen once in a call, when both have been muted for `quietOfferDelay`, and takes the offer
    /// away as soon as that is no longer so, because its words say that both are muted. It goes by the mute buttons
    /// alone and listens to nobody.
    private func followQuietOffer(in run: CallRun) {
        guard let session = center?.session else { return }
        guard session.isQuietEnoughToOffer else {
            run.quietOffer?.cancel()
            run.quietOffer = nil
            if session.quiet.isOffered { center?.session?.quiet.dismissOffer() }
            return
        }
        guard session.quiet.mayOffer, run.quietOffer == nil else { return }
        run.quietOffer = Task { [weak self, weak run, quietOfferDelay] in
            try? await Task.sleep(for: quietOfferDelay)
            guard !Task.isCancelled, let self, let run, run === self.run else { return }
            run.quietOffer = nil
            if center?.session?.isQuietEnoughToOffer == true { center?.session?.quiet.offer() }
        }
    }

    func dismissQuietOffer() {
        center?.session?.quiet.dismissOffer()
    }
}

private nonisolated extension CallSession {
    var isQuietEnoughToOffer: Bool {
        guard case .active = phase else { return false }
        return isMuted && isPartnerMuted && !quiet.isOn && mayGoQuiet
    }
}
