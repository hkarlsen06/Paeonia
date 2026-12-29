import Foundation

/// Sync startup and the sync passes the root runs for launch, foreground,
/// local changes, and pull-to-refresh.
extension RootViewModel {
    /// Waits for the paired read models needed immediately after launch or a
    /// sign-in transition. Location is local-first, but its server-backed
    /// preference may be the only surviving copy after a privacy purge or app
    /// reinstall, so the root reloads the cache only after this pass settles.
    func synchronizePairedPresentationData() async {
        await startSyncIfNeeded()

        guard state == .paired, hasStartedSync, canRunOrdinarySync else {
            return
        }

        _ = await syncService.runOnce(reason: .startup)
    }

    func refreshAfterForegroundActivation() async {
        if await privacyLifecycle.retryPendingOnForeground(),
           let session = currentSession {
            privacyLifecycle.cancelRecovery()
            await resolveAccessRoute(for: session)
        }
        await runSync(reason: .foreground)
        if currentSession != nil {
            await systemSideEffects.reconcileDeliveredNotifications()
        }
    }

    /// Flushes pending local changes (e.g. a queued media answer) to the backend now,
    /// starting sync first if it hasn't begun.
    func syncAfterLocalChange() async {
        await runSync(reason: .localChange)
    }

    /// Pull-to-refresh on Home. The widget sync is triggered alongside this from
    /// the view (see `RootView`).
    func refreshFromHomePull() async {
        await runSync(reason: .manualRefresh)
    }

    private func runSync(reason: SyncRequestReason) async {
        await startSyncIfNeeded()

        guard hasStartedSync, canRunOrdinarySync else {
            return
        }

        _ = await syncService.runOnce(reason: reason)
    }

    func startSyncIfNeeded() async {
        // The purge pauses live feeds and resumes them before it returns here.
        // Starting them now would subscribe the old couple again before the
        // new route commits. The resolution that ran the purge starts sync
        // afterwards.
        guard !privacyLifecycle.hasPendingRetry, inFlightAccessPrivacyPurge == nil else {
            return
        }

        switch authRoute {
        case .signedOut, .onboarding:
            stopObservingAccessChanges()
            return
        case let .limitedAuthenticated(session):
            guard let userID = UUID(uuidString: session.id) else {
                return
            }
            guard canRunOrdinarySync else {
                await withdrawLocationSharingIfLocked(userID: userID)
                return
            }
            observeAccessChanges(for: userID)
            await startSync(for: userID)
        }
    }

    var canRunOrdinarySync: Bool {
        guard let session = currentSession else { return false }
        guard authService is ClerkAuthService else { return true }
        guard let user = UUID(uuidString: session.id) else { return false }
        return keysOpen(EncryptionAccess.shared, for: user)
    }

    /// Protected content and ordinary sync wait until `access` holds keys for this
    /// route. After a departure that means keys without a couple.
    func keysOpen(_ access: EncryptionAccess, for user: UUID) -> Bool {
        access.canOpen(user: user, couple: keyedCoupleID)
    }

    private func withdrawLocationSharingIfLocked(userID: UUID) async {
        guard authProviderSessionIsActive?() == true, storedSessionIsReadable(),
              let service = syncService as? PaeoniaSyncService,
              let clerk = authService as? ClerkAuthService,
              let couple = currentActiveCoupleID,
              let client = try? PaeoniaConvexClientProvider.shared.client() else { return }
        let epoch = sessionEpoch
        let gateway = LiveLocationGateway(client: client)
        let endpoint = LockedLocationWithdrawal.Endpoint(
            currentCouple: { try await gateway.ownLocationSharing()?.coupleID },
            submit: { owner, choice, operation in
                try await gateway.updateLocationSharingPreference(
                    ownerUserID: owner, payload: choice, operation: operation
                )
            }
        )
        await LockedLocationWithdrawal.shared.run(
            session: SyncSession(userID: userID, relationshipCoupleID: couple),
            store: service.pendingOperationStore, endpoint: endpoint
        ) { [weak self] in
            // The session cache is keyed by the currently signed-in Clerk account.
            guard let saved = await clerk.savedSession(), UUID(uuidString: saved.id) == userID,
                  let self, self.sessionEpoch == epoch, self.authProviderSessionIsActive?() == true,
                  let session = self.currentSession, UUID(uuidString: session.id) == userID,
                  self.currentActiveCoupleID == couple, self.storedSessionIsReadable(),
                  self.route.accessResolution?.snapshot.relationshipState?.isActiveRelationship == true,
                  self.inFlightAccessPrivacyPurge == nil, !self.privacyLifecycle.hasPendingRetry
            else { return false }
            return !self.canRunOrdinarySync
        }
    }

    /// Sign-out can finish while this suspends. It checks after every await so
    /// feeds never start, or restart, for a session that has ended.
    private func startSync(for userID: UUID) async {
        let epoch = sessionEpoch
        let syncSession = SyncSession(
            userID: userID,
            activeCoupleID: syncActiveCoupleID,
            relationshipCoupleID: currentActiveCoupleID
        )
        if configuredSyncSession != syncSession {
            await syncService.configure(session: syncSession)
            guard epoch == sessionEpoch else { return }
            configuredSyncSession = syncSession
        }
        // Idempotent. Also restarts feeds that a privacy purge stopped.
        await liveSync?.start(session: syncSession)
        if syncSession.activeCoupleID != nil {
            CallCenter.shared.startWatchingLiveCallsIfNeeded()
        }
        guard epoch == sessionEpoch else {
            // The session ended while the feeds were starting. Stop them,
            // unless someone new is already signed in and owns them.
            if currentSession == nil {
                await liveSync?.stop()
            }
            return
        }

        if !hasStartedSync {
            if let coupleID = syncSession.activeCoupleID {
                // The tabs take in the rest when they are on the screen (`ShareMenuFollowing`).
                await ShareInbox.shared.clearQueued(for: .init(userID: userID, coupleID: coupleID))
            }
            await syncService.start()
            hasStartedSync = true
        }
    }

    private var syncActiveCoupleID: UUID? {
        guard route.accessResolution?.route == .paired else {
            return nil
        }

        return currentActiveCoupleID
    }
}
