import SwiftUI

extension RootView {
    private struct ProtectedSyncIdentity: Equatable {
        let device: EncryptionIdentity
        let history: EncryptionAccessState.HistoryAccess?
    }

    private var protectedSyncIdentity: ProtectedSyncIdentity? {
        guard let device = unlockedIdentity else { return nil }
        let state = EncryptionAccess.shared.state
        return .init(
            device: device,
            history: device.coupleID == nil ? nil : state.historyAccess
        )
    }

    /// The keys open for this person, but not for the couple the route names. The directory
    /// drops an ended couple as soon as the partner leaves or deletes their account, often
    /// before the access feed reports the end, and that feed runs only with ordinary sync,
    /// which waits for keys that match the route. Each finished check changes the value,
    /// so Try again also asks for the route.
    private var routeBehindKeys: Date? {
        let access = EncryptionAccess.shared
        guard let user = encryptionUser, !access.isWorking, access.canOpen(user: user, couple: nil),
              !viewModel.keysOpen(access, for: user) else { return nil }
        return access.lastChecked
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
        #if DEBUG
        if localPartnerCheck != nil { return false }
        #endif
        return encryptionUser == nil || unlockedIdentity != nil
    }

    /// Also true while the server checks saved keys, and without a connection. Then content is
    /// read only, and calls to the server wait or fail.
    var mayReadProtectedContent: Bool {
        mayPresentProtectedContent || EncryptionAccess.shared.canReadOffline(viewModel.offlineMembership)
    }

    private var unlockedIdentity: EncryptionIdentity? {
        let access = EncryptionAccess.shared
        guard let user = encryptionUser, viewModel.keysOpen(access, for: user) else {
            return nil
        }
        return access.activeIdentity
    }

    private var celebratingCouple: UUID? {
        guard viewModel.state == .paired, viewModel.isPairingCelebrationPresented,
              !viewModel.isReunionCelebration else { return nil }
        return viewModel.currentActiveCoupleID
    }

    private var previewingPair: Bool {
        guard viewModel.route.isResolvingAccess, viewModel.state == .paired,
              !viewModel.isPairingCelebrationPresented, let couple = viewModel.currentActiveCoupleID,
              viewModel.route.accessResolution?.hasFinishedFirstDay == false else { return false }
        return !viewModel.pairingCelebrationStore.hasSeenCelebration(forCoupleID: couple)
    }

    private var nextHandoff: RootPairingHandoff {
        let next = committedHandoff
        // A heart that travels from the join screen covers the change by itself.
        guard celebratingCouple != nil, pairingHeart.trip == nil else { return next }
        return pairingHandoff.thenCelebration(next, heartIsArriving: pairingHeartIsArriving)
    }

    private var committedHandoff: RootPairingHandoff {
        guard !viewModel.isReunionCelebration, inviterTask == nil || !mayPresentProtectedContent else { return .idle }
        #if DEBUG
        if let fixture = localPartnerCheck, let couple = celebratingCouple {
            return pairingHandoff.beforeFirstCheck(
                fixture.state, session: DeveloperScenarioFixture.currentUserID, couple: couple, needsHelp: false
            ) ?? .idle
        }
        if !allowsSystemIntegrations,
           let step = DeveloperPartnerJoin.shared.handoff(atInvitation: framedScreen == .pairing) { return step }
        #endif
        return pairingHandoff.updated(
            user: encryptionUser, access: .shared,
            atInvitation: viewModel.state != .paired && (framedScreen == .pairing || framedScreen == .join),
            expectedCouple: celebratingCouple, previewingPair: previewingPair
        )
    }

    private func acceptedInvite(for state: EncryptionAccessState) -> Bool? {
        guard let couple = viewModel.currentActiveCoupleID,
              couple == state.verificationScope?.couple else { return nil }
        return viewModel.route.accessResolution?.snapshot.relationshipState?.acceptedInvite
    }

    var protectedContent: some View {
        let access = EncryptionAccess.shared
        let offline = access.canReadOffline(viewModel.offlineMembership)
        let handoff = nextHandoff
        return Group {
            protectedScreen(access, offline: offline, handoff: handoff)
        }
        .modifier(AppLockRootModifier(isActive: allowsSystemIntegrations, bannerCenter: bannerCenter))
        .onChange(of: handoff, initial: true) { _, value in
            if value.showsHeart != pairingHandoff.showsHeart { pairingHeartIsArriving = value.showsHeart }
            pairingHandoff = value
        }
        .task(id: pairingHeartIsArriving) {
            guard pairingHeartIsArriving else { return }
            do { try await Task.sleep(for: PaeoniaMotion.stateChangeSettled) } catch { return }
            pairingHeartIsArriving = false
        }
        .task(id: access.state.firstPairingCheck) {
            // The directory can shut down feature feeds before the access feed
            // delivers the pairing. Fetch just the account route in that case.
            guard let couple = access.state.firstPairingCheck, let user = encryptionUser,
                  access.userID == user, viewModel.currentActiveCoupleID != couple,
                  let session = viewModel.currentSession, handoff.showsHeart, !previewingPair else { return }
            await viewModel.resolveAccessRoute(for: session)
        }
        .task(id: routeBehindKeys) {
            // A new couple reaches the route and the directory together. Give the directory
            // its moment first, so a pairing goes on to its check instead of a route fetch.
            // The access feed can lag the directory, so ask again a few times.
            for delay in [Duration.seconds(1), .seconds(3), .seconds(10), .seconds(30)] {
                do { try await Task.sleep(for: delay) } catch { return }
                guard !Task.isCancelled, routeBehindKeys != nil else { return }
                await viewModel.refreshRouteFromServer()
            }
        }
        .task(id: handoff) {
            guard case let .connecting(session, reason) = handoff else { return }
            // Both signatures usually arrive together. A longer wait can
            // continue behind the celebration once access confirms the pairing.
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard !Task.isCancelled, pairingHandoff == handoff else { return }
            pairingHandoff = .waiting(session, reason)
        }
        .task(id: encryptionUser) {
            guard let user = encryptionUser else { return }
            await access.observe(
                user: user, prepareHistory: viewModel.historyPreparation(for: user)
            ) { [weak model = viewModel] in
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
            if allowed {
                permissionPrimerCoordinator.resumeFirstSteps(for: viewModel.currentActiveCoupleID)
            } else {
                inviterTask = nil
                bannerCenter.clearPartnerBanners()
            }
        }
        // A successful check can be the first evidence of recovery on an unchanged network path.
        .onChange(of: access.lastChecked) { _, checked in
            guard checked != nil, !access.needsConnection, access.offlineMembership == nil else { return }
            bannerCenter.networkRestored()
            bannerCenter.keysChecked(phase: access.state.phase)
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
        if !allowed && !handoff.showsHeart && !handoff.showsCelebration {
            encryptionGate(access)
        } else {
            followingUsArrival(on: ZStack {
                if handoff.showsCelebration {
                    celebrationBeforeCheck(handoff)
                        .id(handoff)
                } else if handoff.showsHeart {
                    PairingConnectionHeart(showsRetry: handoff.showsOptions, isChecking: access.isWorking, signOut: {
                        // The directory can resolve while the alert is open.
                        guard handoff == nextHandoff, handoff.showsOptions else { return }
                        signOut()
                    }, deleteAccount: deleteAccount) { await retryPairing() }
                    .disabled(viewModel.isWorking)
                    .encryptionIssueBanner(access)
                } else if allowed {
                    // Above the content and not in its safe area, which the navigation bars don't follow:
                    // the notice covered Back and the call button.
                    VStack(spacing: 0) {
                        if offline, access.needsConnection { offlineNotice }
                        routedRootContent
                            .pageCard(VStack(spacing: 0) {
                                if let notificationCard {
                                    permissionPrimerSheet(notificationCard)
                                        // Its button's own animation would move the button apart from the card.
                                        .geometryGroup()
                                        .transition(.move(edge: .top).combined(with: .opacity))
                                }
                            }
                            .animation(reduceMotion ? nil : PaeoniaMotion.pageCard, value: notificationCard))
                    }
                }
            })
            // Only the signed-in person's still-open invitation may fade out.
            // A lock or a change of account removes protected content at once.
            .animation(handoffAnimation(handoff), value: handoff.screen)
            .pairingHeartTravel(pairingHeart)
            .onChange(of: keepPairingHeart(handoff)) { _, keep in
                if !keep { pairingHeart.cancel() }
            }
        }
    }

    @ViewBuilder
    private func encryptionGate(_ access: EncryptionAccess) -> some View {
        let gate = EncryptionGateView(access: access, deleteAccount: deleteAccount) { await viewModel.signOut() }
            .environment(\.encryptionAcceptedInvite, acceptedInvite(for: access.state))
        #if DEBUG
        if let fixture = localPartnerCheck {
            DeveloperEncryptionScreen(fixture: fixture)
                .environment(\.encryptionCameraEnabled, false)
        } else {
            gate
        }
        #else
        gate
        #endif
    }

    // Keep the paired scaffold behind the gate. Without names or asset IDs the
    // celebration uses its local labels. A partner's phone that confirms late, say
    // from a pocket, opens the keys during or after the celebration. The same
    // celebration then shows both profiles and the way to the gift.
    private func celebrationBeforeCheck(_ handoff: RootPairingHandoff) -> some View {
        let opened = mayPresentProtectedContent
        return PairingCelebrationView(
            currentDisplayName: opened ? viewModel.currentSession?.displayName : nil,
            currentProfilePhotoAssetID: opened ? viewModel.currentProfilePhotoAssetID : nil,
            partnerDisplayName: opened ? viewModel.currentPartnerDisplayName : nil,
            partnerProfilePhotoAssetID: opened ? viewModel.currentPartnerProfilePhotoAssetID : nil,
            partnerPhotoStandIn: opened
                ? pairingJoinViewModel.invitationPhoto(of: viewModel.currentPartnerUserID) : nil,
            playsIntro: viewModel.pendingPairingCelebration,
            continuingHeart: pairingHeart.trip != nil || pairingHandoff.showsHeart,
            dismissTitle: opened ? celebrationDismissTitle : .pairingCelebrationGetStartedButton,
            onIntroComplete: {
                guard handoff == nextHandoff else { return }
                viewModel.consumePairingCelebration()
            },
            onDismiss: {
                guard handoff == nextHandoff else { return }
                dismissPairingCelebration()
            }
        )
        .pairingCelebrationColumn()
        .background(.paeoniaBackgroundPrimary)
        // The paired scaffold starts the first day prefetch too. A repeat is ignored. Locked
        // keys drop what loaded, as the paired scaffold does when it goes away.
        .onChange(of: opened ? postPairingContext : nil, initial: true) { _, context in
            if let context { postPairingFlow.prepare(context) } else { postPairingFlow.reset() }
        }
    }

    private func keepPairingHeart(_ handoff: RootPairingHandoff) -> Bool {
        guard !reduceMotion, scenePhase == .active, !AppLockModel.shared.isCovering else { return false }
        return handoff.showsHeart || framedScreen == .join || viewModel.pendingPairingCelebration
    }

    /// While the heart travels, every change under it dissolves, or the invitation would be cut
    /// away and leave the heart sliding over an empty screen.
    private func handoffAnimation(_ handoff: RootPairingHandoff) -> Animation? {
        let carriesHeart = !reduceMotion && pairingHeart.trip != nil
        let returnsStill = reduceMotion && pairingHandoff.showsHeart && handoff.screen == .root
        let celebratesAtOnce = handoff.showsCelebration && pairingHandoff.screen == .root
            && handoff.continues(pairingHandoff)
        guard handoff.showsHeart || carriesHeart || returnsStill || celebratesAtOnce,
              scenePhase == .active, !AppLockModel.shared.isCovering,
              mayFade(to: handoff) else { return nil }
        if carriesHeart { return PairingHeartTravel.dissolve }
        return reduceMotion ? PaeoniaMotion.buttonPress : PaeoniaMotion.stateChange
    }

    private func mayFade(to handoff: RootPairingHandoff) -> Bool {
        #if DEBUG
        if localPartnerCheck != nil || DeveloperPartnerJoin.shared.keyCheck != nil { return true }
        #endif
        guard let user = encryptionUser else { return false }
        return EncryptionAccess.shared.canOpen(user: user, couple: nil) || handoff.continues(pairingHandoff)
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
        .background(.paeoniaBackgroundPrimary)
        .accessibilityIdentifier("encryption.offline.history")
    }

    /// The bootstrap profile omits sealed names until keys are available.
    /// Re-read it and start feature subscriptions only for this same owner.
    private func resumeAfterUnlock(_ identity: EncryptionIdentity, user: UUID) async {
        guard !Task.isCancelled, encryptionUser == user,
              let client = try? PaeoniaConvexClientProvider.shared.client() else { return }
        // A registration that started while the keys were being set up was cut off, and
        // only a success is remembered, so this sends just the ones still missing.
        registerForRemoteNotificationsIfSignedIn(viewModel.currentSession?.id)
        if let name = viewModel.currentSession?.displayName {
            _ = try? await client.seedProfileNameIfAbsent(name)
        }
        guard !Task.isCancelled, encryptionUser == user, unlockedIdentity == identity else { return }
        await showOwnDrawingOnWidget(identity)
        // Right after pairing the partner's phone waits for this name, photo, first drawing
        // and answer, for the celebration and the first-day gift. Share them alongside the rest.
        async let granted: Void = grantAfterPairing(identity, client: client)
        await viewModel.refreshAuthRoute()
        guard !Task.isCancelled, encryptionUser == user, unlockedIdentity == identity else { return }
        await viewModel.startSyncIfNeeded()
        guard !Task.isCancelled, unlockedIdentity == identity, identity.coupleID != nil else { return }
        await performWidgetSyncIfPaired(viewModel.state)
        await granted
    }

    /// Before pairing the widget shows only this person's own first drawing, and only on the phone
    /// it knows as theirs. Until the invite screen nothing told it, so the widget step's widget
    /// stayed on its placeholder and took the keys' approval for someone else's, removing it.
    private func showOwnDrawingOnWidget(_ identity: EncryptionIdentity) async {
        guard allowsSystemIntegrations, identity.coupleID == nil else { return }
        let name = viewModel.currentSession?.displayName
        WidgetSyncIdentityStore.shared.save(
            WidgetSyncIdentity(currentUserID: identity.userID, currentDisplayName: name, partnerDisplayName: nil)
        )
        await viewModel.welcomeFlow.showFirstDrawingOnWidget(authorName: name)
    }

    /// Asks again when a share fails, while this identity stays unlocked: soon, then every two
    /// minutes for about 20 minutes. A sleep that ran out while the app was suspended asks as soon
    /// as it opens. Each step is safe to resend.
    private func grantAfterPairing(_ identity: EncryptionIdentity, client: PaeoniaConvexClient) async {
        guard identity.coupleID != nil else { return }
        let soon: [Duration] = [.zero, .seconds(2), .seconds(5), .seconds(15), .seconds(30), .seconds(60)]
        for delay in soon + Array(repeating: .seconds(120), count: 10) {
            if delay > .zero, (try? await Task.sleep(for: delay)) == nil { return }
            guard await PairingShares.failed(client: client, isCurrent: { unlockedIdentity == identity }) else {
                return
            }
        }
    }
}

extension RootViewModel {
    /// Opens the keys without a screen (`BackgroundSending`), by the same steps as `protectedContent`.
    func openKeys(for user: UUID) async {
        await EncryptionAccess.shared.open(
            user: user, prepareHistory: historyPreparation(for: user)
        ) { [weak self] in
            await self?.confirmedOfflineMembership()
        }
    }

    func historyPreparation(for user: UUID) -> EncryptionAccess.PrepareHistory {
        { [weak self] device, state in
            guard let self else { throw CancellationError() }
            await liveSync?.stop()
            try Task.checkCancellation()
            hasStartedSync = false
            // An unpaired person can also export and seal new work. Finish
            // any interrupted deletions before installing this session.
            guard await privacyLifecycle.retryPending() else {
                if let session = currentSession { schedulePrivacyPurgeRecovery(for: session) }
                throw ContentProtectionError.locked
            }
            noteKeysOpening(of: device.coupleID)
            try await syncService.prepareHistory(for: user) {
                try await HistoryRefresh.apply(owner: user, couple: device.coupleID, history: state.historyAccess)
            }
        }
    }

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
