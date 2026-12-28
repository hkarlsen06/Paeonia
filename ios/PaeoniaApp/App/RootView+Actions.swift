import SwiftUI

/// User actions the routed screens forward to the root, and the root's
/// reactions to session, state, and invite-code changes.
extension RootView {
    var pendingJoinInvite: PendingJoinInvite? {
        get { inviteDelivery.pending }
        nonmutating set { inviteDelivery.pending = newValue }
    }

    func signInWithApple() {
        Task {
            await viewModel.signInWithApple(using: appleSignInProvider)
        }
    }

    func signInWithGoogle() {
        Task {
            await viewModel.signInWithGoogle()
        }
    }

    /// A code typed on the paywall, the invite screen or the join screen. The server
    /// checks it. A code that does not work keeps the code sheet open, and the banner
    /// says why. Once the sheet takes a code it becomes the pending code, which shows
    /// the join screen for it.
    var joinCodeSubmission: PairingCodeSubmission {
        PairingCodeSubmission(check: checkJoinCode) { invite in
            guard let owner = viewModel.currentSession?.id, owner == pairingJoinViewModel.checkedUserID,
                  pairingJoinViewModel.checkedCode == invite.code else {
                invite.discard()
                return
            }
            pendingJoinInvite = invite
        }
    }

    /// The server turned the saved code down. The person said they are joining, so the
    /// join screen stays and asks for a new code. Only "Invite my partner instead" forgets
    /// the code and starts the steps for someone who starts the couple.
    func joinInviteRefused(_ refused: PendingJoinInvite) {
        guard pendingJoinInvite?.code == refused.code, pendingJoinInvite?.reference == refused.reference else {
            return
        }
        withAnimation(PaeoniaMotion.stateChange) {
            pendingJoinInvite = refused
        }
    }

    private func checkJoinCode(_ invite: PendingJoinInvite) async -> Bool {
        guard await pairingJoinViewModel.checkCode(
            invite.code, currentUserID: viewModel.currentSession?.id, reference: invite.reference
        ) else {
            if let error = pairingJoinViewModel.lastError {
                bannerCenter.show(error.banner, for: .pairingCode)
            }
            return false
        }
        bannerCenter.dismiss(for: .pairingCode)
        return true
    }

    func completeOnboarding(displayName: String, profilePhotoData: Data?) {
        Task {
            await viewModel.completeOnboarding(
                displayName: displayName,
                timeZoneID: TimeZone.current.identifier,
                profilePhotoData: profilePhotoData
            )
        }
    }

    func signOut() {
        Task {
            await viewModel.signOut()
        }
    }

    func deleteAccount() {
        Task {
            await viewModel.deleteAccount(reauthenticatingWith: appleSignInProvider)
        }
    }

    func subscriptionChanged() {
        Task {
            await viewModel.refreshAfterSubscriptionChange()
        }
    }

    func inviteAccepted() {
        guard let owner = viewModel.currentSession?.id, owner == pairingJoinViewModel.checkedUserID else { return }
        pairingHandoff.acceptedInvite()
        Task {
            guard viewModel.currentSession?.id == owner else { return }
            // Let stateChanged clear the code. A stale refresh can still
            // report the pre-join route while the live update is on its way.
            await viewModel.refreshAfterInviteAccepted()
        }
    }

    func refreshPairing() {
        Task {
            await viewModel.refreshAfterPairingChange()
        }
    }

    func acknowledgeRelationshipEnded() {
        Task {
            await viewModel.acknowledgeRelationshipEnded()
        }
    }

    /// The person who started the couple lands on Us, where onboarding ends on the things
    /// to try, as the joiner's first day does, or on the partner after a letter
    /// (`spotlightFirstSteps`). A reunion goes back to Us as it was.
    func dismissPairingCelebration() {
        if asksAboutWaitingLetter() { return }
        let endsOnboarding = !viewModel.celebrationLeadsToFirstDay && !viewModel.isReunionCelebration
        // Someone who used their partner's code, or got a former partner back, knows who is here.
        if !endsOnboarding { waitingLetter?.meetPartner() }
        if celebrationOpensUs, usArrival.leave() {
            leaveCelebrationForUs()
            return
        }
        withAnimation(pairedScreenAnimation) {
            viewModel.dismissPairingCelebration()
        }
        if endsOnboarding {
            spotlightFirstSteps()
        }
    }

    /// A written or deferred reply goes straight to the tabs, where today's
    /// question remains available. Otherwise the question closes the first day.
    func endFirstDaySequence() {
        SwipeLessons[.justUs].holdPeeks(on: .now)
        let destination = postPairingFlow.destination
        deepLink = destination
        withAnimation(pairedScreenAnimation) {
            viewModel.endFirstDaySequence()
            if destination != .firstDayAnswer {
                viewModel.firstDayQuestionClosed()
            }
        }
    }

    func sessionChanged(from previousUserID: String?, to userID: String?) {
        // An invite code belongs to the person who was signed in. Clear it once
        // their session goes away or someone else's starts, whether they signed
        // out, deleted the account, or the session ended on its own. A code saved
        // while signed out stays for whoever signs in next.
        if !Self.keepsJoinInviteCode(from: previousUserID, to: userID) {
            pairingJoinViewModel.endSession()
            pendingJoinInvite = nil
        }
        // Signing back in as the same person starts the steps before the paywall over.
        if userID == nil {
            inviterSetup.reset()
        }

        guard allowsSystemIntegrations else {
            return
        }

        if let userID {
            PaeoniaStoreKitService.shared.configure(userID: userID)
        } else {
            PaeoniaStoreKitService.shared.stopTransactionListener()
        }

        // Once signed in, get an APNs token so the backend can send the silent
        // push that wakes us to sync a partner's drawing. The cold launch does
        // this after the intro instead.
        if isLaunchIntroComplete {
            registerForRemoteNotificationsIfSignedIn(userID)
        }
    }

    /// A streak payment that waits is sent again, at once when the subscription it waited for is back.
    func resendWaitingStreakPayment(accessReturned: Bool = false) {
        guard allowsSystemIntegrations, viewModel.state == .paired else { return }
        Task { await PaeoniaStoreKitService.shared.resendWaitingStreakPayment(accessReturned: accessReturned) }
    }

    func stateChanged(from previous: AppState, to state: AppState) {
        dismissResolvedBanners(in: state)
        if previous == .pairedPaywalled { resendWaitingStreakPayment(accessReturned: true) }
        if state != .paired {
            permissionPrimerCoordinator.dismiss()
            permissionPrimerCoordinator.resumeFirstSteps(for: nil)
            isUsageQuestionPresented = false
            // The celebration before the keys check loads the first day without the paired
            // scaffold, whose disappearance would otherwise end it.
            postPairingFlow.reset()
        }
        switch state {
        case .paired where inviterTask == .question && mayPresentProtectedContent:
            showPartnerJoinedDuringTask()
        case .paired, .unpaired, .invitePending:
            break
        default:
            // The invite screen is gone, so no task of its own is open any more.
            inviterTask = nil
        }
        // A paired couple cannot join anyone. Drop a code left over from an
        // invite accepted just before the app closed, or saved on an old link.
        if Self.blocksJoining(state) {
            pendingJoinInvite = nil
            isRecoveringInvite = false
        }
        if isLaunchIntroComplete {
            syncWidgetIfPaired(state)
        }
        updateAppShortcutParameters(for: state)
    }

    private func dismissResolvedBanners(in state: AppState) {
        if state != .onboarding { bannerCenter.dismiss(for: .onboarding) }
        if state != .relationshipEndedNotice { bannerCenter.dismiss(for: .acknowledgeRelationship) }
        if Self.blocksJoining(state) {
            bannerCenter.dismiss(for: .pairingCode)
            bannerCenter.dismiss(for: .pairingInvite)
            bannerCenter.dismiss(for: .pairingShare)
            bannerCenter.dismiss(for: .restoreRequest)
        }
        if state == .paired || state == .unpaired || state == .invitePending {
            bannerCenter.dismiss(for: .paywallProducts)
            bannerCenter.dismiss(for: .paywallPurchase)
        }
    }

    /// The partner joined while the inviter is answering. The celebration
    /// waits for the task to close, and this says why nothing else happened yet.
    private func showPartnerJoinedDuringTask() {
        bannerCenter.show(
            .info(
                title: String(localized: .pairingJoinedDuringTaskTitle(partnerNameForCopy)),
                message: String(localized: .pairingJoinedDuringTaskMessage),
                systemImage: "heart.fill",
                timing: .fixed(.seconds(6))
            )
        )
    }

    /// Wait for the account and launch overlay. A cold launch and a second
    /// link opened while the app is running take the same path.
    var inviteFeedback: PairingInviteDelivery.Feedback? {
        guard scenePhase == .active, isLaunchIntroComplete else { return nil }
        return inviteDelivery.feedback(for: viewModel.state)
    }

    func respondToInvite(_ feedback: PairingInviteDelivery.Feedback) {
        inviteDelivery.acknowledge()
        isRecoveringInvite = feedback == .enterCode
        if feedback == .alreadyPaired {
            pendingJoinInvite = nil
            showAlreadyPairedNotice()
        }
    }

    /// Until profile setup is complete, manual entry just saves a code for
    /// later. A signed-in partner sees the usual preview before approving.
    var recoverySubmission: PairingCodeSubmission {
        switch viewModel.state {
        case .unpaired, .invitePending, .limitedAuthenticated:
            joinCodeSubmission
        default:
            PairingCodeSubmission(accept: { pendingJoinInvite = $0 })
        }
    }

    private func showAlreadyPairedNotice() {
        bannerCenter.show(
            .info(
                title: String(localized: .rootJoinLinkAlreadyPairedTitle),
                message: String(localized: .rootJoinLinkAlreadyPairedMessage),
                systemImage: "heart.fill"
            )
        )
    }

    static func keepsJoinInviteCode(from previousUserID: String?, to userID: String?) -> Bool {
        guard let previousUserID else { return true }
        return userID.map { AuthUserIdentity.matches(previousUserID, $0) } ?? false
    }

    private static func blocksJoining(_ state: AppState) -> Bool {
        state == .paired || state == .pairedPaywalled
    }
}
