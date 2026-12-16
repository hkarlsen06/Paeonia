import SwiftUI

extension RootView {
    private struct ProtectedSyncIdentity: Equatable {
        let device: EncryptionIdentity
        let ownRevision: UUID?
        let partnerRevision: UUID?
        let history: EncryptionAccessState.HistoryAccess?
    }

    private var protectedSyncIdentity: ProtectedSyncIdentity? {
        guard let device = unlockedIdentity else { return nil }
        let state = EncryptionAccess.shared.state
        return .init(
            device: device, ownRevision: state.ownImportRevision,
            partnerRevision: device.coupleID == nil ? nil : state.partnerImportRevision,
            history: device.coupleID == nil ? nil : state.historyAccess
        )
    }

    private var encryptionUser: UUID? {
        guard allowsSystemIntegrations, viewModel.authService is ClerkAuthService,
              let id = viewModel.currentSession?.id else { return nil }
        switch viewModel.state {
        case .accountClosed, .deletingAccount, .unauthenticated: return nil
        default: break
        }
        return UUID(uuidString: id)
    }

    var mayPresentProtectedContent: Bool {
        encryptionUser == nil || unlockedIdentity != nil
    }

    private var unlockedIdentity: EncryptionIdentity? {
        let access = EncryptionAccess.shared
        guard let user = encryptionUser, access.canOpen(user: user, couple: viewModel.currentActiveCoupleID) else {
            return nil
        }
        return access.activeIdentity
    }

    private var nextHandoff: RootPairingHandoff {
        guard !isLaunchExperienceActive, !inviterTaskIsOpen, !viewModel.isReunionCelebration else { return .idle }
        return pairingHandoff.updated(
            user: encryptionUser, access: .shared,
            atInvitation: framedScreen == .pairing || framedScreen == .join,
            expectedCouple: viewModel.pendingPairingCelebration ? viewModel.currentActiveCoupleID : nil
        )
    }

    var protectedContent: some View {
        let access = EncryptionAccess.shared
        let offline = access.canReadOffline(viewModel.offlineMembership)
        let handoff = nextHandoff
        return Group {
            protectedScreen(access, offline: offline, handoff: handoff)
        }
        .onChange(of: handoff, initial: true) { _, value in
            pairingHandoff = value
        }
        .task(id: handoff) {
            guard case let .connecting(session, reason) = handoff else { return }
            // Both signatures usually arrive together. If one phone isn't open,
            // show the existing invitation help and manual check instead.
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard !Task.isCancelled, pairingHandoff == handoff else { return }
            pairingHandoff = .waiting(session, reason)
        }
        .task(id: encryptionUser) {
            guard let user = encryptionUser else { return }
            await access.observe(user: user, prepareHistory: { [weak model = viewModel] device, state in
                guard let model else { throw CancellationError() }
                await model.liveSync?.stop()
                try Task.checkCancellation()
                model.hasStartedSync = false
                // An unpaired person can also export and seal new work. Finish
                // any interrupted deletions before installing this session.
                guard await model.privacyLifecycle.retryPending() else {
                    if let session = model.currentSession { model.schedulePrivacyPurgeRecovery(for: session) }
                    throw ContentProtectionError.locked
                }
                try await model.syncService.prepareHistory(for: user) {
                    try await LegacyRefresh.apply(
                        owner: user, couple: device.coupleID, ownRevision: state.ownImportRevision,
                        partnerRevision: state.partnerImportRevision, history: state.historyAccess
                    )
                }
            }) { [weak model = viewModel] in
                await model?.confirmedOfflineMembership()
            }
        }
        .task(id: access.state.phase) {
            guard encryptionUser != nil else { return }
            await access.waitForApproval()
        }
        .task(id: protectedSyncIdentity) {
            guard let user = encryptionUser else { return }
            guard let sync = protectedSyncIdentity else {
                if viewModel.hasStartedSync {
                    await viewModel.liveSync?.stop()
                    await viewModel.syncService.stop()
                    viewModel.hasStartedSync = false
                    await viewModel.systemSideEffects.endCall()
                    await viewModel.systemSideEffects.leaveAppPresence()
                }
                return
            }
            await resumeAfterUnlock(sync.device, user: user)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { access.cancelCloudSave() }
            if phase == .active, encryptionUser != nil {
                Task { await access.perform(.refresh) }
            }
        }
        .onChange(of: mayPresentProtectedContent && viewModel.inFlightAccessPrivacyPurge == nil) { _, allowed in
            if !allowed { bannerCenter.clearPartnerBanners() }
        }
        // A successful check can be the first evidence of recovery on an unchanged network path.
        .onChange(of: access.lastChecked) { _, checked in
            guard checked != nil, !access.needsConnection else { return }
            bannerCenter.networkRestored()
            if access.state.phase != .unavailable { bannerCenter.dismiss(for: .encryptionUnavailable) }
        }
        .onChange(of: viewModel.currentActiveCoupleID) { previous, _ in
            if previous != nil { bannerCenter.clearPartnerBanners() }
            if encryptionUser != nil { Task { await access.perform(.refresh) } }
        }
        .onChange(of: viewModel.offlineMembership) { _, current in
            access.recheckMembership(current)
            if current != nil, access.needsConnection {
                Task { await access.perform(.refresh) }
            }
        }
    }

    @ViewBuilder
    private func protectedScreen(
        _ access: EncryptionAccess, offline: Bool, handoff: RootPairingHandoff
    ) -> some View {
        let allowed = mayPresentProtectedContent || offline
        if !allowed && !handoff.showsHeart {
            EncryptionGateView(access: access) { await viewModel.signOut() }
        } else {
            ZStack {
                if handoff.showsHeart {
                    PairingConnectionHeart(showsRetry: handoff.showsOptions, signOut: {
                        // The directory can resolve while the alert is open.
                        guard handoff == nextHandoff, handoff.showsOptions else { return }
                        signOut()
                    }) { await retryPairing() }
                    .disabled(access.isWorking || viewModel.isWorking)
                    .encryptionIssueBanner(access)
                } else if allowed {
                    routedRootContent
                        .safeAreaInset(edge: .top, spacing: 0) {
                            if offline { offlineNotice }
                        }
                }
            }
            // Only the signed-in person's still-open invitation may fade out.
            // A lock or a change of account removes protected content at once.
            .animation(handoffAnimation(handoff), value: handoff.showsHeart)
            .pairingHeartTravel(pairingHeart)
            .onChange(of: keepPairingHeart(handoff)) { _, keep in
                if !keep { pairingHeart.cancel() }
            }
        }
    }

    private func keepPairingHeart(_ handoff: RootPairingHandoff) -> Bool {
        guard !reduceMotion, scenePhase == .active, !AppLockModel.shared.isCovering else { return false }
        return handoff.showsHeart || framedScreen == .join || viewModel.pendingPairingCelebration
    }

    private func handoffAnimation(_ handoff: RootPairingHandoff) -> Animation? {
        guard handoff.showsHeart || (reduceMotion && pairingHandoff.showsHeart),
              let user = encryptionUser, scenePhase == .active, !AppLockModel.shared.isCovering,
              EncryptionAccess.shared.canOpen(user: user, couple: nil) else { return nil }
        if !reduceMotion, pairingHeart.trip != nil { return PairingHeartTravel.dissolve }
        return reduceMotion ? PaeoniaMotion.buttonPress : PaeoniaMotion.stateChange
    }

    private func retryPairing() async {
        let access = EncryptionAccess.shared
        guard let user = encryptionUser, !access.isWorking else { return }
        let generation = access.generation
        let previous = access.lastChecked
        let issue = await access.perform(.refresh, userInitiated: true)
        guard encryptionUser == user, access.generation == generation, !Task.isCancelled else { return }
        await viewModel.refreshAfterPairingChange()
        guard issue == nil, access.generation == generation, !Task.isCancelled,
              pairingHandoff.finishIfUnpaired(after: previous, access: access, route: viewModel.route) else { return }
        // The accepted code may have been consumed. Fetch a new preview.
        pairingJoinViewModel.clearCheckedCode()
    }

    private var offlineNotice: some View {
        Label {
            Text(.encryptionOfflineHistory)
        } icon: {
            Image(systemName: "wifi.slash")
        }
        .font(.footnote)
        .padding(.horizontal)
        .padding(.vertical, PaeoniaSpacing.space8)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .accessibilityIdentifier("encryption.offline.history")
    }

    /// The bootstrap profile omits sealed names until keys are available.
    /// Re-read it and start feature subscriptions only for this same owner.
    private func resumeAfterUnlock(_ identity: EncryptionIdentity, user: UUID) async {
        guard !Task.isCancelled, encryptionUser == user,
              let client = try? PaeoniaConvexClientProvider.shared.client() else { return }
        if EncryptionAccess.shared.state.earlierContent == nil, let name = viewModel.currentSession?.displayName {
            _ = try? await client.seedProfileNameIfAbsent(name)
        }
        if identity.coupleID != nil { try? await client.shareProfileNameIfNeeded() }
        guard !Task.isCancelled, encryptionUser == user, unlockedIdentity == identity else { return }
        await viewModel.refreshAuthRoute()
        guard !Task.isCancelled, encryptionUser == user, unlockedIdentity == identity else { return }
        await viewModel.startSyncIfNeeded()
        guard !Task.isCancelled, unlockedIdentity == identity, identity.coupleID != nil else { return }
        await performWidgetSyncIfPaired(viewModel.state)
        await grantAfterPairing(identity, client: client)
    }

    private func grantAfterPairing(_ identity: EncryptionIdentity, client: PaeoniaConvexClient) async {
        guard !Task.isCancelled, unlockedIdentity == identity else { return }
        try? await client.rewrapPrePairMedia()
        guard !Task.isCancelled, unlockedIdentity == identity else { return }
        try? await client.grantFirstDayAnswer()
        guard !Task.isCancelled, unlockedIdentity == identity else { return }
        _ = try? await LiveBoardGamesGateway(client: client).shareMarkDrawnBeforePairing()
    }
}

extension RootViewModel {
    var offlineMembership: OfflineMembership? {
        guard state == .paired, authService is ClerkAuthService, authProviderSessionIsActive?() != false,
              storedSessionIsReadable(), inFlightAccessPrivacyPurge == nil, !privacyLifecycle.hasPendingRetry,
              let session = currentSession, session.profileStatus == .complete,
              let localOwner = deviceOwnerStore.ownerUserID, AuthUserIdentity.matches(localOwner, session.id),
              let user = UUID(uuidString: session.id), let couple = currentActiveCoupleID,
              let partner = currentPartnerUserID,
              route.accessResolution?.snapshot.relationshipState?.isActiveRelationship == true
        else { return nil }
        return OfflineMembership(owner: user, couple: couple, partner: partner)
    }

    /// The cached Clerk session must designate this device's owner. A visible
    /// paired route alone can be a preview while the app resolves access.
    func confirmedOfflineMembership() async -> OfflineMembership? {
        let epoch = sessionEpoch
        guard let member = offlineMembership, let clerk = authService as? ClerkAuthService,
              let saved = await clerk.savedSession(), UUID(uuidString: saved.id) == member.owner,
              saved.profileStatus == .complete,
              let access = await syncedAccessResolution(for: saved, hasPendingInvite: false),
              access.route == .paired, access.activeCoupleID == member.couple,
              access.partnerUserID == member.partner, epoch == sessionEpoch, offlineMembership == member
        else { return nil }
        return member
    }
}
