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
        // The saved state can be older than what an earlier build opened here, so it notes nothing.
        case .fallback: return
        }
        // Behind the paywall a couple shows even when the former one's content could not be deleted.
        if let couple = resolution.keyedCoupleID, deviceOwnerStore.canOpen(couple) {
            deviceOwnerStore.heldCoupleID = couple
        }
    }

    /// At launch, before `heldCoupleID` counts for anything. A build that keeps no such note can have
    /// run since the last launch: an earlier one before this update, or one that was put back for a while.
    func settleHeldCouple() async {
        guard let accessSnapshotStore,
              let owner = deviceOwnerStore.ownerUserID.flatMap(UUID.init(uuidString:)),
              let opened = try? await accessSnapshotStore.openedCoupleIDs(ownerUserID: owner) else { return }
        let state = try? await accessSnapshotStore.load(ownerUserID: owner)?.relationshipState
        let saved = state.flatMap { $0.isActiveRelationship ? $0.coupleID : nil }

        if let held = deviceOwnerStore.heldCoupleID {
            let known = deviceOwnerStore.knownCoupleIDs.union([held])
            let hasOpenedAnother = !opened.isSubset(of: known)
            // A purge takes a couple off the list, and up to 1.1 a lapsed subscription did too. With the held
            // one off it, any other couple here can have opened since. The exception is a saved state that is
            // only older than what the server said last.
            let unsaved = deviceOwnerStore.unsavedCoupleID
            let others = opened.union(saved.map { [$0] } ?? []).subtracting([held, unsaved].compactMap(\.self))
            let isSavedStateOlder = unsaved == held && others.isSubset(of: known)
            let isReplaced = !opened.contains(held) && !others.isEmpty && !isSavedStateOlder
            // What is here can be the other couple's, so nothing may go.
            if hasOpenedAnother || isReplaced { deviceOwnerStore.heldCoupleID = nil }
        }
        deviceOwnerStore.knownCoupleIDs.formUnion(opened)

        // The saved state tells whose content this is, unless the keys of another couple ever opened
        // here. An earlier build could open a newer couple before it saved it, and then nobody can tell.
        if let saved, deviceOwnerStore.heldCoupleID == nil, deviceOwnerStore.unsavedCoupleID == nil,
           opened == [saved] {
            deviceOwnerStore.heldCoupleID = saved
        }

        // No other couple's keys opened here since the chats were last cleared, so whatever is unsent is
        // theirs. 1.1 noted the held couple too, also on a phone where an earlier build mixed two.
        if let held = deviceOwnerStore.heldCoupleID, opened == [held] {
            systemSideEffects.claimUnsentMessages(ownerUserID: owner, for: held)
        }
    }

    /// The keys of `couple` are about to open here, which can be before the route names it.
    func noteKeysOpening(of couple: UUID?) {
        if let couple { deviceOwnerStore.knownCoupleIDs.insert(couple) }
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
        let nextCouple = resolution.keyedCoupleID
        // Noted first, so an app that is killed before the content is gone never opens on it again.
        if permanently, let nextCouple { deviceOwnerStore.unsavedCoupleID = nextCouple }
        let purgeTask = Task {
            // The server ended a former couple's call together with the couple, so with a next couple
            // this can only be theirs, such as the one the person just answered.
            if permanently, nextCouple == nil { await systemSideEffects.endCall() }
            await systemSideEffects.endGameLiveActivities()
            let saved = try? await accessSnapshotStore?.load(ownerUserID: ownerUserID)
            let result = await syncService.purgeRelationshipAccess(
                ownerUserID: ownerUserID,
                permanently: permanently
            )
            // Not before, so an app killed on the way here starts over. Work that is left is on the
            // phone's list by now, and a couple opens only once that is empty.
            if permanently, result != .recordsFailedWithoutDurableRetry {
                await saveAgain(saved, for: nextCouple)
                deviceOwnerStore.knownCoupleIDs = []
                deviceOwnerStore.heldCoupleID = nextCouple
            }
            return result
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

    /// The purge takes the saved access state too. When that was already the next couple's, the phone
    /// needs it to open them without a connection. The live feed may have saved a newer one by now, and
    /// an old end of a couple that came back is no use.
    private func saveAgain(_ saved: AccessSyncSnapshot?, for nextCouple: UUID?) async {
        guard let saved, let nextCouple, let state = saved.relationshipState, state.isActiveRelationship,
              state.coupleID == nextCouple, let accessSnapshotStore,
              (try? await accessSnapshotStore.load(ownerUserID: saved.ownerUserID)) == nil else { return }
        try? await accessSnapshotStore.save(saved)
    }

    /// Nil when `resolution` needs no purge. False hides relationship surfaces
    /// that can come back; true removes relationship content for good.
    ///
    /// While the server has named a couple that this phone has not saved, only the server can end
    /// it. Without an answer, an older saved state hides the couple's content and deletes nothing.
    ///
    /// A person is in one couple at a time. So once the server or the live feed names another one than
    /// this phone holds, the held one is over, and all of it goes before the new one opens. By then
    /// nothing here is the new couple's, except what a purge always leaves: the waiting letter and
    /// what the person made for their first day.
    private func purgePermanence(
        for resolution: AccessRouteResolution,
        from source: AccessSource,
        ownerUserID: UUID,
        previous: AccessRouteResolution?
    ) async -> Bool? {
        if !deviceOwnerStore.canOpen(resolution.keyedCoupleID) { return true }
        let hasUnsavedCouple = deviceOwnerStore.unsavedCoupleID != nil
        // At most hidden so far, even when the older state on screen already showed an end, or the app
        // was killed before all of it was gone.
        let endsHeldCouple = source != .fallback && resolution.keyedCoupleID == nil
            && (hasUnsavedCouple || deviceOwnerStore.heldCoupleID != nil)
        if !endsHeldCouple, Self.alreadyPurged(resolution, previous: previous) { return nil }
        let permanently = source != .fallback || !hasUnsavedCouple
        switch resolution.route {
        case .pairedPaywalled:
            // Entitlement can return. Hide downloaded relationship surfaces,
            // but keep canonical local drafts, memories, and pending writes.
            return false
        case .relationshipEndedNotice, .accountClosed:
            // A ban ended the relationship too, and the server no longer answers
            // that account, so the ended notice never arrives to clear it.
            return permanently
        case .limitedAuthenticated, .unpaired, .invitePending:
            if let relationshipState = resolution.snapshot.relationshipState {
                return Self.isKnownEndedRelationship(relationshipState) ? permanently : nil
            }
            // After retention removes the ended relationship row, the current
            // snapshot is intentionally empty. The prior in-memory or persisted
            // snapshot is the only cold-launch proof that this is access loss
            // rather than a person who has never paired.
            let hadRelationship = if endsHeldCouple { true } else {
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
