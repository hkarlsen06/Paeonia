import SwiftUI

/// The screens in the root's frame between sign-in and the paired app, which
/// `RootView+Screens.swift` routes to.
extension RootView {
    /// The single-purpose notices about the account or the relationship.
    @ViewBuilder
    func accountNoticeScreen(_ screen: RootFramedScreen) -> some View {
        switch screen {
        case .relationshipEnded:
            RelationshipEndedNoticeView(
                isWorking: viewModel.isWorking,
                reportablePartner: ReportablePartner(viewModel.route.accessResolution?.snapshot.relationshipState),
                onAcknowledge: acknowledgeRelationshipEnded
            )
        case .accountClosed:
            AccountClosedView(
                isWorking: viewModel.isWorking,
                onSignOut: signOut,
                onDeleteAccount: deleteAccount
            )
        default:
            AuthDeletingAccountView()
        }
    }

    /// A former partner used this person's code and asked to bring back what they had.
    @ViewBuilder
    var restoreRequestScreen: some View {
        if let request = viewModel.currentRestoreRequest {
            RelationshipRestoreRequestView(
                request: request,
                session: viewModel.currentSession,
                model: featureDependencies.restoreRequestModel,
                onAnswered: refreshPairing
            )
        }
    }

    @ViewBuilder
    var inviterSetupScreen: some View {
        if let userID = viewModel.currentSession?.id {
            InviterSetupView(
                model: inviterSetup,
                welcomeFlow: viewModel.welcomeFlow,
                ownerUserID: userID,
                authorName: viewModel.currentSession?.displayName,
                firstDay: featureDependencies.inviterFirstDayModel,
                joinCodeSubmission: joinCodeSubmission
            )
        }
    }

    var paywallScreen: some View {
        PaywallView(
            session: viewModel.currentSession,
            audience: paywallAudience,
            reportablePartner: ReportablePartner(viewModel.route.accessResolution?.snapshot.relationshipState),
            isCheckingAccess: viewModel.route.isResolvingAccess,
            claimant: subscriptionClaimant,
            arrival: paywallArrival.cue,
            loadFirstDrawing: { await viewModel.welcomeFlow.firstDrawingImage() },
            onPurchaseConfirmed: subscriptionChanged,
            joinCodeSubmission: joinCodeSubmission,
            onSignOut: signOut,
            onUnpaired: refreshPairing,
            onDeleteAccount: deleteAccount,
            viewModel: featureDependencies.paywallViewModel,
            presentationOverride: featureDependencies.paywallPresentationOverride
        )
    }

    /// The account the paywall may let in without a tap. Nil while something covers the paywall, while a
    /// sign-out or another account action runs, and while a partner's link or code is on its way in.
    private var subscriptionClaimant: SubscriptionClaimant? {
        guard isLaunchIntroComplete, !AppLockModel.shared.isCovering, !viewModel.isWorking else { return nil }
        return SubscriptionClaimant(
            route: viewModel.route,
            isJoiningPartner: pendingJoinInvite != nil || isRecoveringInvite || inviteFeedback != nil
        )
    }

    /// A paired-but-unentitled couple gets the paired paywall (clear partner
    /// context plus an unpair action), worded for whether this person paid;
    /// everyone else on the paywall is a signed-in user who is not paired yet,
    /// told so when their first drawing waits to send.
    var paywallAudience: PaywallAudience {
        switch viewModel.state {
        case .pairedPaywalled:
            .paired(partnerName: viewModel.currentPartnerDisplayName, lapsedAccess: viewModel.currentLapsedAccess)
        default:
            viewModel.welcomeFlow.hasWaitingDrawing ? .unpairedWithDrawing : .unpaired
        }
    }

    /// A subscribed user who is not paired yet.
    var pairingScreen: some View {
        PairingInviteView(
            session: viewModel.currentSession,
            viewModel: featureDependencies.pairingInviteViewModel,
            firstDayModel: featureDependencies.inviterFirstDayModel,
            showsManageSubscription: viewModel.currentOwnAccess == .appStoreSubscription,
            joinCodeSubmission: joinCodeSubmission,
            onRefreshAccess: refreshPairing,
            onSignOut: signOut,
            onDeleteAccount: deleteAccount
        )
        .environment(\.inviterTaskOpenChanged, InviterTaskOpenAction { task in
            // A question can finish loading once the partner has joined, or behind the join screen.
            // By then there is no invite screen for it to open over.
            if task == nil || (framedScreen == .pairing && viewModel.state != .paired) { inviterTask = task }
        })
        .environment(
            \.inviterTaskJoiner,
            viewModel.state == .paired && inviterTask != nil && mayPresentProtectedContent ? partnerNameForCopy : nil
        )
        // The celebration waits until the letter or the question has closed over this screen. Their
        // partner is here, so it must not ask them to invite anyone in that second.
        .opacity(viewModel.state == .paired ? 0 : 1)
        // With nothing open over it this screen is empty, so the celebration stops waiting.
        .task(id: viewModel.state == .paired) {
            while viewModel.state == .paired, inviterTask != nil, (try? await Task.sleep(for: .seconds(1))) != nil {
                if !PaeoniaAppWindow.isCovered { inviterTask = nil }
            }
        }
    }

    /// Someone with a partner's code from a link, the welcome screen, the paywall
    /// or the invite screen. Without a subscription of their own it replaces the
    /// paywall.
    var joinScreen: some View {
        PairingJoinView(
            viewModel: pairingJoinViewModel,
            invite: pendingJoinInvite,
            session: viewModel.currentSession,
            replacesPaywall: viewModel.state == .limitedAuthenticated,
            joinCodeSubmission: joinCodeSubmission,
            onAccepted: inviteAccepted,
            onRefused: joinInviteRefused,
            onForgetCode: { pendingJoinInvite = nil },
            onSignOut: signOut,
            onDeleteAccount: deleteAccount,
            hasInterruptedSetup: viewModel.welcomeFlow.interruptedByInvite,
            hasWaitingDrawing: { viewModel.welcomeFlow.hasWaitingDrawing }
        )
    }
}
