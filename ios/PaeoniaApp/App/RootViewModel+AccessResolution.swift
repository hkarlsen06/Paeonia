import Foundation
import UIKit

/// Access resolution: choosing the signed-in route from the server, the live
/// access feed, or the snapshot saved on this phone, and running the privacy
/// purge that an ended or paywalled relationship requires before it shows.
/// The session and paired access state saved on this phone, read at launch.
nonisolated struct SavedLaunchState: Sendable {
    let session: AuthSession
    let resolution: AccessRouteResolution
    /// Both avatars' photos, decoded, by media asset id.
    let profilePhotos: [UUID: UIImage]
}

extension RootViewModel {
    /// `launchAccess` is the access state the launch call already returned. With
    /// it the route settles without another server call.
    func resolveAccessRoute(for session: AuthSession, launchAccess: RemoteAccessSnapshot? = nil) async {
        let generation = beginAccessResolution()
        let previous = route.session.map { AuthUserIdentity.matches($0.id, session.id) } == true
            ? route.accessResolution : nil
        route = .resolvingAccess(session, previous: previous, holding: route.appState)
        let hasPendingInvite = inviteStore.loadInvite(for: session.id) != nil

        if let launchAccess {
            let resolution = AccessRouteResolver().resolution(for: launchAccess, hasPendingInvite: hasPendingInvite)
            await finishAccessResolution(generation, resolution: resolution, for: session)
            return
        }

        guard let accessRouteService else {
            let fallback = await fallbackAccessResolution(for: session, previous: previous)
            await finishAccessResolution(generation, resolution: fallback, for: session)
            return
        }

        // On a cold launch there is nothing on screen yet. If the server is slow,
        // show the state saved on this phone instead of holding the launch screen.
        let savedPreview = previous == nil
            ? scheduleSavedAccessPreview(for: session, generation: generation)
            : nil
        defer { savedPreview?.cancel() }

        let resolution: AccessRouteResolution
        do {
            resolution = try await resolveAccessRetryingKeyChange(
                accessRouteService, hasPendingInvite: hasPendingInvite
            )
        } catch {
            resolution = await fallbackAccessResolution(for: session, previous: previous)
        }
        savedPreview?.cancel()
        await finishAccessResolution(generation, resolution: resolution, for: session)
    }

    /// Asks the server for the route, for when the keys moved on before the route did. It takes
    /// over only with an answer and only when no other resolution started meanwhile, such as the
    /// access feed's report that the relationship ended, whose purge may still run. A failed call
    /// changes nothing, because the route saved on this phone can be from before a pairing.
    func refreshRouteFromServer() async {
        guard case let .limitedAuthenticated(session) = authRoute, let accessRouteService,
              inFlightAccessPrivacyPurge == nil, route.isAccessSettled else { return }
        let started = accessResolutionGeneration
        let hasPendingInvite = inviteStore.loadInvite(for: session.id) != nil
        // The root stops asking once the keys move on, and an answer that is on its way still counts.
        let answer = Task {
            try await resolveAccessRetryingKeyChange(accessRouteService, hasPendingInvite: hasPendingInvite)
        }
        guard let resolution = try? await answer.value, started == accessResolutionGeneration,
              let currentSession, AuthUserIdentity.matches(currentSession.id, session.id),
              route.isAccessSettled, route.accessResolution != resolution else { return }
        await finishAccessResolution(beginAccessResolution(), resolution: resolution, for: session)
        await startSyncIfNeeded()
    }

    /// Cold launch with a session and a saved paired access state on this phone:
    /// shows Home on the first frame, before the server answers. Like the preview
    /// after `savedAccessGracePeriod`, it only changes what is visible. It does
    /// not commit the route, purge, or celebrate. The launch result (or the live
    /// feed) settles all of that, and a different answer moves the person off
    /// Home. Every other saved state keeps waiting for the server, since a
    /// wrong paywall, onboarding or invite screen is worse than a short wait.
    func showSavedLaunchPreview() async {
        let generation = PaeoniaImageMemoryCache.generation
        let pending = savedLaunchState ?? Task { await loadSavedLaunchState() }
        savedLaunchState = nil
        guard case .launching = route,
              let saved = await pending.value,
              // The read suspended. Only the first, empty launch route may be replaced.
              case .launching = route,
              inFlightAccessPrivacyPurge == nil
        else {
            return
        }

        // Before Home is built, so its avatars start with the photos instead of initials.
        for (mediaAssetID, photo) in saved.profilePhotos {
            PaeoniaImageMemoryCache.store(photo, for: mediaAssetID, generation: generation)
        }
        route = .resolvingAccess(saved.session, previous: saved.resolution, holding: .launching)
    }

    /// The saved session and paired access state to open Home with, or nil. It
    /// needs the signed-in account's saved session, a saved snapshot that routes
    /// to `.paired`, and local data that belongs to this account.
    func loadSavedLaunchState() async -> SavedLaunchState? {
        guard let session = await authService.savedSession(),
              session.profileStatus == .complete,
              let owner = deviceOwnerStore.ownerUserID,
              AuthUserIdentity.matches(owner, session.id),
              let resolution = await syncedAccessResolution(
                for: session,
                hasPendingInvite: inviteStore.loadInvite(for: session.id) != nil
              ),
              resolution.route == .paired
        else {
            return nil
        }

        let photos = await decodedSavedPhotos(
            [session.profilePhotoAssetID, resolution.partnerProfilePhotoAssetID].compactMap(\.self)
        )
        return SavedLaunchState(session: session, resolution: resolution, profilePhotos: photos)
    }

    /// Reads the photos from this phone and decodes them concurrently at avatar resolution. A photo
    /// that was never downloaded or does not decode is left out, and its avatar loads it as usual.
    private func decodedSavedPhotos(_ mediaAssetIDs: [UUID]) async -> [UUID: UIImage] {
        guard let savedProfilePhotos, !mediaAssetIDs.isEmpty else {
            return [:]
        }

        return await withTaskGroup(of: (UUID, UIImage)?.self, returning: [UUID: UIImage].self) { group in
            for mediaAssetID in mediaAssetIDs {
                group.addTask {
                    guard let data = await savedProfilePhotos.profilePhotoData(for: mediaAssetID),
                          let image = await MemoryImageDecoding.downsample(
                              data, maxPixelSize: ProfilePhotoLoader.avatarMaxPixelSize
                          )
                    else {
                        return nil
                    }
                    return (mediaAssetID, image)
                }
            }
            var photos: [UUID: UIImage] = [:]
            for await pair in group {
                if let (id, image) = pair {
                    photos[id] = image
                }
            }
            return photos
        }
    }

    /// After `savedAccessGracePeriod`, shows a saved paired snapshot as the
    /// visible state of a still-running resolution, so Home opens with what is
    /// on this phone. It does not commit the route, purge, or celebrate. The
    /// server result (or the live feed) settles all of that. Other saved states
    /// keep waiting, since their screens need the server anyway.
    private func scheduleSavedAccessPreview(
        for session: AuthSession,
        generation: Int
    ) -> Task<Void, Never> {
        let gracePeriod = savedAccessGracePeriod
        return Task { [weak self] in
            do {
                try await Task.sleep(for: gracePeriod)
            } catch {
                return
            }

            guard let self,
                  let saved = await self.syncedAccessResolution(
                    for: session,
                    hasPendingInvite: self.inviteStore.loadInvite(for: session.id) != nil
                  ),
                  saved.route == .paired,
                  !Task.isCancelled,
                  generation == self.accessResolutionGeneration,
                  case .resolvingAccess(let currentSession, .none, let holding) = self.route,
                  AuthUserIdentity.matches(currentSession.id, session.id)
            else {
                return
            }

            self.route = .resolvingAccess(currentSession, previous: saved, holding: holding)
        }
    }

    func observeAccessChanges(for userID: UUID) {
        guard accessObservation?.userID != userID else {
            return
        }

        accessObservation?.task.cancel()
        // Subscribe before the task starts so a write that lands in between is not missed.
        let changes = LocalStoreChanges.changes(in: .access)
        let task = Task { [weak self] in
            for await change in changes where change.ownerUserID == userID {
                guard let self else {
                    return
                }
                await self.applyLiveAccessSnapshot()
            }
        }
        accessObservation = (userID, task)
    }

    func stopObservingAccessChanges() {
        accessObservation?.task.cancel()
        accessObservation = nil
    }

    /// Routes from the snapshot the live access feed just stored. Covers a partner
    /// accepting an invite, leaving or blocking, an entitlement change, and
    /// partner name, photo, or start date edits. An unchanged snapshot (a
    /// resubscribe, or the echo of an HTTP re-resolve) does nothing.
    private func applyLiveAccessSnapshot() async {
        guard let session = currentSession, route.isAccessSettled || route.isResolvingAccess else {
            return
        }

        let hasPendingInvite = inviteStore.loadInvite(for: session.id) != nil
        guard let resolution = await syncedAccessResolution(
            for: session,
            hasPendingInvite: hasPendingInvite
        ) else {
            return
        }

        // The store read suspended. Sign-out, account deletion, or a user change may have won.
        guard let currentSession,
              AuthUserIdentity.matches(currentSession.id, session.id),
              route.isAccessSettled || route.isResolvingAccess,
              !(route.isAccessSettled && route.accessResolution == resolution)
        else {
            return
        }

        // Claim the generation so an older HTTP resolve that is still in flight
        // cannot overwrite this newer snapshot.
        let generation = beginAccessResolution()
        await finishAccessResolution(generation, resolution: resolution, for: session)
        await startSyncIfNeeded()
    }

    func syncedAccessResolution(
        for session: AuthSession,
        hasPendingInvite: Bool
    ) async -> AccessRouteResolution? {
        guard let userID = UUID(uuidString: session.id),
              let accessSnapshotStore
        else {
            return nil
        }

        guard let snapshot = try? await accessSnapshotStore.load(ownerUserID: userID) else {
            return nil
        }

        let routeSnapshot = AccessRouteSnapshot(
            userEntitlement: snapshot.userEntitlement,
            coupleEntitlement: snapshot.coupleEntitlement,
            relationshipState: snapshot.relationshipState,
            restoreRequest: snapshot.restoreRequest,
            hasPendingInvite: hasPendingInvite,
            isBanned: snapshot.isBanned
        )

        return AccessRouteResolution(
            route: AccessRouteResolver().route(for: routeSnapshot),
            snapshot: routeSnapshot
        )
    }

    private func fallbackAccessResolution(
        for session: AuthSession,
        previous: AccessRouteResolution?
    ) async -> AccessRouteResolution {
        let hasPendingInvite = inviteStore.loadInvite(for: session.id) != nil

        if let syncedResolution = await syncedAccessResolution(
            for: session,
            hasPendingInvite: hasPendingInvite
        ) {
            return syncedResolution
        }

        if let previous {
            return previous
        }

        return AccessRouteResolution(
            route: hasPendingInvite ? .invitePending : .limitedAuthenticated,
            snapshot: AccessRouteSnapshot(
                userEntitlement: nil,
                coupleEntitlement: nil,
                relationshipState: nil,
                hasPendingInvite: hasPendingInvite
            )
        )
    }

    /// A lock or unlock while the call ran cuts it off with `ContentProtectionError`, which says
    /// nothing about access. The keys settle within a moment, so ask again before falling back to
    /// what this phone saved, which can still show a relationship that just ended.
    private func resolveAccessRetryingKeyChange(
        _ service: any AccessRouteServicing, hasPendingInvite: Bool
    ) async throws -> AccessRouteResolution {
        for delay in [Duration.milliseconds(500), .seconds(2)] {
            do {
                return try await service.resolveAccess(hasPendingInvite: hasPendingInvite)
            } catch is ContentProtectionError {
                try await Task.sleep(for: delay)
            }
        }
        return try await service.resolveAccess(hasPendingInvite: hasPendingInvite)
    }

    func beginAccessResolution() -> Int {
        accessResolutionGeneration += 1
        return accessResolutionGeneration
    }

    func invalidateAccessResolution() {
        accessResolutionGeneration += 1
    }

    /// Commits `resolution` if no newer resolution, sign-out, or user change won
    /// in the meantime. `previous` is whatever is on screen at commit time, which
    /// may be a saved preview shown while the server was slow.
    private func finishAccessResolution(
        _ generation: Int,
        resolution: AccessRouteResolution,
        for session: AuthSession
    ) async {
        // Every access commit waits for an older privacy purge, including a
        // newer `.paired` result. This prevents a stale ended/paywalled result
        // from continuing to clear caches after the new route becomes visible.
        if let pendingPurge = inFlightAccessPrivacyPurge {
            let purgeResult = await pendingPurge.task.value
            privacyLifecycle.record(purgeResult)
        }

        guard generation == accessResolutionGeneration else {
            return
        }

        let previous = route.accessResolution
        await purgePrivateRelationshipDataIfNeeded(
            for: resolution,
            ownerSession: session,
            previous: previous
        )

        // Privacy cleanup is asynchronous. A sign-out, user change, or newer
        // access resolution may have won while it ran, so never let the older
        // result restore a stale route afterwards.
        guard generation == accessResolutionGeneration else {
            return
        }

        if resolution.route == .paired || privacyLifecycle.hasPendingRetry,
           !(await privacyLifecycle.retryPending()) {
            schedulePrivacyPurgeRecovery(for: session)
            // An ended or hidden relationship must still leave the screen.
            if resolution.route == .paired { return }
        }

        guard generation == accessResolutionGeneration else { return }
        applyAccessResolution(resolution, for: session)
    }

    func schedulePrivacyPurgeRecovery(for session: AuthSession) {
        privacyLifecycle.scheduleRecovery { [weak self] in
            guard let self,
                  let currentSession = self.currentSession,
                  AuthUserIdentity.matches(currentSession.id, session.id) else {
                return
            }
            await self.resolveAccessRoute(for: session)
            if self.authService is ClerkAuthService { await EncryptionAccess.shared.perform(.refresh) }
            await self.startSyncIfNeeded()
        }
    }

    private func purgePrivateRelationshipDataIfNeeded(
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
