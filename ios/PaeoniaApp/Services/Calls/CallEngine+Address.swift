import Foundation

/// Someone who pauses their location during a call hides their IP address from the partner's phone too, as in a
/// call that starts while they are paused (`docs/features/calling.md`).
extension CallEngine {
    /// Follows this person's pause for as long as the call runs, made on this phone or on another of theirs.
    func followOwnPause(in run: CallRun) {
        run.pauseWatch?.cancel()
        run.pauseWatch = Task { [weak self, weak run] in
            let changes = LocalStoreChanges.changes(in: .locationVisibility)
            await self?.hideAddressIfPaused(in: run)
            for await _ in changes {
                guard !Task.isCancelled else { return }
                await self?.hideAddressIfPaused(in: run)
            }
        }
    }

    private func hideAddressIfPaused(in run: CallRun?) async {
        guard let run, run === self.run, !run.isFinished, let media = run.media, !media.servers.relayOnly,
              await Self.isPausedByThisPerson() else { return }
        let callID = run.callID
        let isHidden = await media.hideAddress { [backend] in try await backend.iceServers(callID: callID) }
        guard !isHidden, run === self.run, !run.isFinished, run.media === media, media.isConnected else { return }
        center?.session?.stillShowsAddress = true
    }

    /// What the phone knows, so it holds before the server has heard of the pause.
    private static func isPausedByThisPerson() async -> Bool {
        guard PaeoniaLocalStore.isReadable, let me = PendingSyncAccess.currentIdentity, let coupleID = me.coupleID
        else { return false }
        let store = SwiftDataLocationVisibilityRepository(container: PaeoniaLocalStore.shared.container)
        guard let row = try? await store.load(ownerUserID: me.userID, coupleID: coupleID) else { return false }
        return row.viewerSharingEnabled && row.pausedUntil(at: .now) != nil
    }

    func dismissAddressNotice() {
        center?.session?.stillShowsAddress = false
    }
}
