import Foundation

/// The privacy purge that a new access state requires before it shows.
extension RootViewModel {
    func purgePrivateRelationshipDataIfNeeded(
        for resolution: AccessRouteResolution,
        ownerSession: AuthSession,
        previous: AccessRouteResolution?
    ) async {
        let generation = accessResolutionGeneration
        guard let ownerUserID = UUID(uuidString: ownerSession.id),
              let permanently = await purgePermanence(
                for: resolution,
                ownerUserID: ownerUserID,
                previous: previous
              ),
              generation == accessResolutionGeneration
        else {
            return
        }

        // Register the purge before waiting on calls or Live Activities. An
        // account switch during either await must join this whole transition.
        let purgeID = UUID()
        let purgeTask = Task {
            if permanently { await systemSideEffects.endCall() }
            await systemSideEffects.endGameLiveActivities()
            return await syncService.purgeRelationshipAccess(
                ownerUserID: ownerUserID,
                permanently: permanently
            )
        }
        inFlightAccessPrivacyPurge = (purgeID, purgeTask)
        let purgeResult = await purgeTask.value
        privacyLifecycle.record(purgeResult)
        if inFlightAccessPrivacyPurge?.id == purgeID {
            inFlightAccessPrivacyPurge = nil
        }
        // The purge locked this phone's keys, but the encryption check still holds its
        // last answer. Check again so the person who stays signed in gets them back,
        // even when a newer resolution took over. Sign-out closes the check first.
        if authService is ClerkAuthService {
            Task { await EncryptionAccess.shared.perform(.refresh) }
        }
    }

    /// Nil when `resolution` needs no purge. False hides relationship surfaces
    /// that can come back; true removes relationship content for good.
    private func purgePermanence(
        for resolution: AccessRouteResolution,
        ownerUserID: UUID,
        previous: AccessRouteResolution?
    ) async -> Bool? {
        if Self.alreadyPurged(resolution, previous: previous) { return nil }
        switch resolution.route {
        case .pairedPaywalled:
            // Entitlement can return. Hide downloaded relationship surfaces,
            // but keep canonical local drafts, memories, and pending writes.
            return false
        case .relationshipEndedNotice:
            return true
        case .accountClosed:
            // The ban ended the relationship, and the server no longer answers
            // this account, so the ended notice never arrives to clear it.
            return true
        case .limitedAuthenticated, .unpaired, .invitePending:
            if let relationshipState = resolution.snapshot.relationshipState {
                return Self.isKnownEndedRelationship(relationshipState) ? true : nil
            }
            // After retention removes the ended relationship row, the current
            // snapshot is intentionally empty. The prior in-memory or persisted
            // snapshot is the only cold-launch proof that this is access loss
            // rather than a person who has never paired.
            return await hadPriorRelationship(ownerUserID: ownerUserID, previous: previous) ? true : nil
        case .paired:
            return nil
        }
    }

    // The server keeps the ended row through acknowledgement and retention.
    // A fresh export or draft started after that separation is the owner's.
    private static func alreadyPurged(_ current: AccessRouteResolution, previous: AccessRouteResolution?) -> Bool {
        guard let previous, current.route != .accountClosed else { return false }
        if previous.route == .pairedPaywalled, current.route == .pairedPaywalled {
            return previous.activeCoupleID == current.activeCoupleID
        }
        guard let prior = previous.snapshot.relationshipState, isKnownEndedRelationship(prior) else { return false }
        guard let state = current.snapshot.relationshipState else { return true }
        return state.coupleID == prior.coupleID && state.endedAt == prior.endedAt && isKnownEndedRelationship(state)
    }

    private func hadPriorRelationship(
        ownerUserID: UUID,
        previous: AccessRouteResolution?
    ) async -> Bool {
        if previous?.snapshot.relationshipState != nil {
            return true
        }

        guard let accessSnapshotStore else {
            return false
        }

        do {
            return try await accessSnapshotStore
                .load(ownerUserID: ownerUserID)?
                .relationshipState != nil
        } catch {
            // An unavailable history store is not proof of relationship loss.
            // Keep local pending work rather than deleting it speculatively.
            return false
        }
    }

    private static func isKnownEndedRelationship(
        _ relationshipState: RemoteRelationshipState
    ) -> Bool {
        if relationshipState.endedAt != nil {
            return true
        }

        return switch (relationshipState.relationshipStatus, relationshipState.memberStatus) {
        case (.ended, _),
             (.deleted, _),
             (_, .left),
             (_, .endedNoticePending),
             (_, .endedNoticeSeen):
            true
        default:
            false
        }
    }
}
