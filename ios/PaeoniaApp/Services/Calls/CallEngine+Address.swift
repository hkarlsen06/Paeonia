import Foundation

/// Someone who pauses their location during a call hides their IP address from the partner's phone too, as in a
/// call that starts while they are paused (`docs/features/calling.md`).
extension CallEngine {
    /// Follows this person's pause for as long as the call runs, made on this phone or on another of theirs. Called
    /// again when the phone joins another network, where a relay that was silent may answer.
    func followOwnPause(in run: CallRun) {
        run.pauseWatch?.cancel()
        run.pauseWatch = Task { [weak self, weak run] in
            let changes = LocalStoreChanges.changes(in: .locationVisibility)
            await self?.followOwnPauseNow(in: run)
            for await _ in changes {
                guard !Task.isCancelled else { return }
                await self?.followOwnPauseNow(in: run)
            }
        }
    }

    private func followOwnPauseNow(in run: CallRun?) async {
        let isPaused = await Self.isPausedByThisPerson()
        guard let run, isCurrent(run), let media = run.media else { return }
        guard isPaused else {
            run.saidAddressShows = false
            forgetSilentRelay(in: run)
            return
        }
        let callID = run.callID
        let isHidden = await media.hideAddress { [backend] in try await backend.iceServers(callID: callID) }
        if isCurrent(run) { run.machine.isRelaySilent = media.isRelaySilent }
        // They can share again before a silent relay has had its time to answer.
        let isStillPaused = await Self.isPausedByThisPerson()
        guard isCurrent(run), run.media === media, isStillPaused else { return }
        if isHidden {
            dismissAddressNotice()
        } else if !run.saidAddressShows {
            run.saidAddressShows = true
            center?.session?.stillShowsAddress = true
        }
    }

    private func isCurrent(_ run: CallRun) -> Bool {
        !Task.isCancelled && run === self.run && !run.isFinished
    }

    /// What the phone knows, so it holds before the server has heard of the pause.
    private static func isPausedByThisPerson() async -> Bool {
        guard PaeoniaLocalStore.isReadable, let me = PendingSyncAccess.currentIdentity, let coupleID = me.coupleID
        else { return false }
        let store = SwiftDataLocationVisibilityRepository(container: PaeoniaLocalStore.shared.container)
        guard let row = try? await store.load(ownerUserID: me.userID, coupleID: coupleID) else { return false }
        return row.viewerSharingEnabled && row.pausedUntil(at: .now) != nil
    }

    /// The relay carries the call, or nothing has to go through it any more. A timeout after this has another reason.
    func forgetSilentRelay(in run: CallRun) {
        run.media?.isRelaySilent = false
        run.machine.isRelaySilent = false
        dismissAddressNotice()
    }

    func dismissAddressNotice() {
        guard center?.session?.stillShowsAddress == true else { return }
        center?.session?.stillShowsAddress = false
    }
}
