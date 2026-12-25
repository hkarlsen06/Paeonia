import Foundation

/// The privacy purge that a new access state requires before it shows.
extension RootViewModel {
    enum AccessSource {
        /// The server answered this app. Nothing is saved yet.
        case server
        /// The live feed saved it on this phone.
        case feed
        /// The server could not be asked, so this is what the phone knew before.
        case fallback
    }

    /// Notes a couple the server named, before it is on screen and anything can be written in it.
    /// It counts as unsaved until `forgetSavedCouple` or the live feed finds it on this phone.
    func noteCouple(in resolution: AccessRouteResolution, from source: AccessSource) {
        switch source {
        case .server: deviceOwnerStore.unsavedCoupleID = resolution.keyedCoupleID
        case .feed: deviceOwnerStore.unsavedCoupleID = nil
        case .fallback: break
        }
    }

    func forgetSavedCouple(for session: AuthSession) async {
        guard let couple = deviceOwnerStore.unsavedCoupleID,
              await syncedAccessResolution(for: session, hasPendingInvite: false)?.keyedCoupleID == couple,
              deviceOwnerStore.unsavedCoupleID == couple else { return }
        deviceOwnerStore.unsavedCoupleID = nil
    }

    func purgePrivateRelationshipDataIfNeeded(
        for resolution: AccessRouteResolution,
        from source: AccessSource,
        ownerSession: AuthSession,
        previous: AccessRouteResolution?
    ) async {
        let generation = accessResolutionGeneration
        guard let ownerUserID = UUID(uuidString: ownerSession.id),
              let permanently = await purgePermanence(
                for: resolution,
                from: source,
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
    ///
    /// While the server has named a couple that this phone has not saved, only the server can end
    /// it. Without an answer, an older saved state hides the couple's content and deletes nothing.
    private func purgePermanence(
        for resolution: AccessRouteResolution,
        from source: AccessSource,
        ownerUserID: UUID,
        previous: AccessRouteResolution?
    ) async -> Bool? {
        let hasUnsavedCouple = deviceOwnerStore.unsavedCoupleID != nil
        // At most hidden so far, even when the older state on screen already showed an end.
        let endsUnsavedCouple = source != .fallback && hasUnsavedCouple && resolution.keyedCoupleID == nil
        if !endsUnsavedCouple, Self.alreadyPurged(resolution, previous: previous) { return nil }
        let permanently = source != .fallback || !hasUnsavedCouple
        switch resolution.route {
        case .pairedPaywalled:
            // Entitlement can return. Hide downloaded relationship surfaces,
            // but keep canonical local drafts, memories, and pending writes.
            return false
        case .relationshipEndedNotice:
            return permanently
        case .accountClosed:
            // The ban ended the relationship, and the server no longer answers
            // this account, so the ended notice never arrives to clear it.
            return permanently
        case .limitedAuthenticated, .unpaired, .invitePending:
            if let relationshipState = resolution.snapshot.relationshipState {
                return Self.isKnownEndedRelationship(relationshipState) ? permanently : nil
            }
            // After retention removes the ended relationship row, the current
            // snapshot is intentionally empty. The prior in-memory or persisted
            // snapshot is the only cold-launch proof that this is access loss
            // rather than a person who has never paired.
            let hadRelationship = if endsUnsavedCouple { true } else {
                await hadPriorRelationship(ownerUserID: ownerUserID, previous: previous)
            }
            return hadRelationship ? permanently : nil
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
