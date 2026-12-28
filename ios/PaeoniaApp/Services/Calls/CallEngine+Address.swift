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
        guard let run, let media = run.media, let until = await hiddenUntil(in: run, media) else { return }
        let callID = run.callID
        let isHidden = await media.hideAddress { [backend] in try await backend.iceServers(callID: callID) }
        guard isCurrent(run), run.media === media else { return }
        run.machine.isRelaySilent = media.isRelaySilent
        // Nothing in the store changes when a pause runs out.
        look(again: until, in: run)
        // They can share again before a silent relay has had its time to answer.
        guard await Self.ownSharing() != .on, isCurrent(run), run.media === media else { return }
        if isHidden {
            dismissAddressNotice()
        } else if !run.saidAddressShows {
            run.saidAddressShows = true
            center?.session?.stillShowsAddress = true
        }
    }

    /// Until when this phone hides its address in the call, or nil when it doesn't.
    private func hiddenUntil(in run: CallRun, _ media: CallMediaSession) async -> Date? {
        var sharing = await Self.ownSharing()
        if sharing == .on, media.servers.relayOnly {
            // The server's word from before the pause can arrive after it and say "on" for a moment.
            try? await Task.sleep(for: .seconds(2))
            sharing = await Self.ownSharing()
        }
        guard isCurrent(run), run.media === media else { return nil }
        run.pauseLook?.cancel()
        switch sharing {
        case .on:
            run.saidAddressShows = false
            forgetSilentRelay(in: run)
            media.stopHidingAddress()
            return nil
        case let .paused(until):
            return until
        case .unknown:
            return media.servers.relayOnly ? .distantFuture : nil
        }
    }

    private func look(again moment: Date, in run: CallRun) {
        run.pauseLook = Task { [weak self, weak run] in
            try? await Task.sleep(for: .seconds(min(max(1, moment.timeIntervalSinceNow), 300)))
            guard !Task.isCancelled, let self, let run, isCurrent(run) else { return }
            followOwnPause(in: run)
        }
    }

    private func isCurrent(_ run: CallRun) -> Bool {
        !Task.isCancelled && run === self.run && !run.isFinished
    }

    /// What the phone knows, so it holds before the server has heard of the pause.
    private static func ownSharing() async -> CallOwnSharing {
        guard PaeoniaLocalStore.isReadable, let me = PendingSyncAccess.currentIdentity, let coupleID = me.coupleID
        else { return .unknown }
        let store = SwiftDataLocationVisibilityRepository(container: PaeoniaLocalStore.shared.container)
        guard let row = try? await store.load(ownerUserID: me.userID, coupleID: coupleID) else { return .unknown }
        return CallOwnSharing(row, at: .now)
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

/// This person's own location sharing, as a call sees it.
nonisolated enum CallOwnSharing: Equatable {
    case on
    case paused(until: Date)
    /// Off, or the phone can't tell. A call that hides the address goes on hiding it, because someone who turns
    /// sharing off during a pause hides more than before.
    case unknown

    init(_ row: LocationVisibilitySnapshot, at now: Date) {
        if !row.viewerSharingEnabled {
            self = .unknown
        } else if let until = row.pausedUntil(at: now) {
            self = .paused(until: until)
        } else {
            self = .on
        }
    }
}
