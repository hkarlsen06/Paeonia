import SwiftUI

/// The screens between sign-in and the paired app.
enum RootFramedScreen: Hashable {
    case onboarding
    case paywall
    case pairing
    /// Joining a partner through their code, in place of the paywall or pairing.
    case join
    /// A former partner used this person's code and asked to bring back what they had.
    case restoreRequest
    case relationshipEnded
    case accountClosed
    case deletingAccount
}

/// The routed screens. Each `AppState` maps to one screen, except that a saved
/// partner code shows the join screen in place of the paywall or pairing.
extension RootView {
    /// The routed surfaces crossfade into each other instead of swapping in one
    /// frame. The screens between sign-in and the paired app share one frame, so
    /// from profile setup through the paywall to pairing the background stays and
    /// only the content changes. A fade only, so Reduce Motion needs no branch.
    /// Under the launch overlay the first screen appears whole instead, so it is all
    /// there when the overlay fades.
    var routedRootContent: some View {
        ZStack {
            if let framedScreen {
                PaeoniaScreenFrame(progress: onboardingProgress(framedScreen)) {
                    framedContent(framedScreen)
                        .id(framedScreen)
                        .transition(routeTransition)
                }
                .transition(routeTransition)
            } else {
                unframedContent
                    .transition(routeTransition)
            }
        }
        .animation(PaeoniaMotion.meaningfulMoment, value: viewModel.state)
        // Saving or forgetting a partner's code swaps screens without a state change.
        .animation(PaeoniaMotion.meaningfulMoment, value: framedScreen)
        .modifier(AppLockRootModifier(isActive: allowsSystemIntegrations, bannerCenter: bannerCenter))
        .sheet(isPresented: $viewModel.isShowingDataExport) {
            DataExportScreen()
        }
        .onChange(of: CallStartRequests.shared.waiting != nil && meetsScreenWithoutCalls, initial: true) { _, drops in
            if drops { CallStartRequests.shared.drop(because: "the app shows a screen without calls") }
        }
        // A call start request that still waits must not ring when the app comes back.
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { CallStartRequests.shared.drop(because: "the app went to the background") }
        }
    }

    /// The launch has finished on a screen other than the paired app, such as sign-in, pairing or
    /// the paywall. A call start request that waits is dropped there, so it never rings once the
    /// person gets through.
    private var meetsScreenWithoutCalls: Bool {
        viewModel.state != .launching && !(viewModel.state == .paired && framedScreen == nil)
    }

    private var routeTransition: AnyTransition {
        isLaunchExperienceActive ? .identity : .opacity
    }

    private var framedScreen: RootFramedScreen? {
        // The partner joined while the inviter was answering. The invite screen stays
        // until the answers close, so they aren't cut off.
        if viewModel.state == .paired, inviterTaskIsOpen {
            return .pairing
        }

        // The answer to a former partner comes before anything else the invite screen offers.
        if viewModel.state == .unpaired || viewModel.state == .invitePending, viewModel.currentRestoreRequest != nil {
            return .restoreRequest
        }

        // A partner's code takes the place of the paywall and the invite screen.
        if PendingJoinInviteFlowResolver().shouldPresentInviteAcceptance(
            for: viewModel.state,
            pendingInviteCode: pendingJoinInviteCode
        ) {
            return .join
        }

        return switch viewModel.state {
        case .onboarding:
            .onboarding
        case .limitedAuthenticated, .pairedPaywalled:
            .paywall
        case .unpaired, .invitePending:
            .pairing
        case .relationshipEndedNotice:
            .relationshipEnded
        case .accountClosed:
            .accountClosed
        case .deletingAccount:
            .deletingAccount
        case .launching, .unauthenticated, .paired:
            nil
        }
    }

    /// How far through onboarding `screen` is, for its progress bar. A saved
    /// partner's code means this person joins.
    private func onboardingProgress(_ screen: RootFramedScreen) -> Double? {
        let stage: OnboardingStage? = switch screen {
        case .onboarding:
            .profile
        case .paywall:
            // The paired paywall is not part of onboarding.
            viewModel.state == .limitedAuthenticated ? .access : nil
        case .join:
            .access
        case .pairing:
            .invite
        case .restoreRequest, .relationshipEnded, .accountClosed, .deletingAccount:
            nil
        }
        guard let stage else {
            return nil
        }
        return OnboardingProgress.fraction(
            path: pendingJoinInviteCode == nil ? .starting : .joining,
            stage: stage
        )
    }

    @ViewBuilder
    private func framedContent(_ screen: RootFramedScreen) -> some View {
        switch screen {
        case .onboarding:
            AuthOnboardingView(
                session: viewModel.currentSession,
                isWorking: viewModel.isWorking,
                isPhotoRequired: pendingJoinInviteCode == nil,
                onCompleteOnboarding: completeOnboarding,
                onSignOut: signOut,
                onDeleteAccount: deleteAccount
            )
        case .paywall:
            paywallScreen
        case .pairing:
            pairingScreen
        case .join:
            joinScreen
        case .restoreRequest:
            restoreRequestScreen
        case .relationshipEnded, .accountClosed, .deletingAccount:
            accountNoticeScreen(screen)
        }
    }

    /// The single-purpose notices about the account or the relationship.
    @ViewBuilder
    private func accountNoticeScreen(_ screen: RootFramedScreen) -> some View {
        switch screen {
        case .relationshipEnded:
            RelationshipEndedNoticeView(
                isWorking: viewModel.isWorking,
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
    private var restoreRequestScreen: some View {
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
    private var unframedContent: some View {
        switch viewModel.state {
        case .unauthenticated:
            welcomeScreen
                .transition(routeTransition)
        case .paired:
            pairedScaffold
                .transition(routeTransition)
        default:
            // Only seen under the cold-launch overlay.
            Color.paeoniaBackgroundPrimary
                .ignoresSafeArea()
                .transition(routeTransition)
        }
    }

    private var welcomeScreen: some View {
        WelcomeFlowView(
            model: viewModel.welcomeFlow,
            isWorking: viewModel.isWorking,
            signingInWith: viewModel.signingInWith,
            pendingInviteCode: pendingJoinInviteCode,
            onAppleSignIn: signInWithApple,
            onGoogleSignIn: signInWithGoogle,
            onSendEmailCode: viewModel.sendEmailSignInCode(to:),
            onVerifyEmailCode: viewModel.signInWithEmailCode,
            onSubmitInviteCode: captureInviteCode,
            onForgetInviteCode: { pendingJoinInviteCode = nil }
        )
    }

    private var paywallScreen: some View {
        PaywallView(
            session: viewModel.currentSession,
            audience: paywallAudience,
            isCheckingAccess: viewModel.route.isResolvingAccess,
            onPurchaseConfirmed: subscriptionChanged,
            joinCodeSubmission: joinCodeSubmission,
            onSignOut: signOut,
            onUnpaired: refreshPairing,
            onDeleteAccount: deleteAccount,
            viewModel: featureDependencies.paywallViewModel,
            presentationOverride: featureDependencies.paywallPresentationOverride
        )
    }

    /// A paired-but-unentitled couple gets the paired paywall (clear partner
    /// context plus an unpair action), worded for whether this person paid;
    /// everyone else on the paywall is a signed-in user who is not paired yet,
    /// told so when their first drawing waits to send.
    private var paywallAudience: PaywallAudience {
        switch viewModel.state {
        case .pairedPaywalled:
            .paired(partnerName: viewModel.currentPartnerDisplayName, lapsedAccess: viewModel.currentLapsedAccess)
        default:
            viewModel.welcomeFlow.hasWaitingDrawing ? .unpairedWithDrawing : .unpaired
        }
    }

    /// A subscribed user who is not paired yet.
    private var pairingScreen: some View {
        PairingInviteView(
            session: viewModel.currentSession,
            viewModel: featureDependencies.pairingInviteViewModel,
            firstDayModel: featureDependencies.inviterFirstDayModel,
            showsManageSubscription: viewModel.currentOwnAccess == .appStoreSubscription,
            joinCodeSubmission: joinCodeSubmission,
            onRefreshAccess: refreshPairing
        )
        .environment(\.inviterTaskOpenChanged, InviterTaskOpenAction { isOpen in
            inviterTaskIsOpen = isOpen
        })
    }

    /// Someone with a partner's code from a link, the welcome screen, the paywall
    /// or the invite screen. Without a subscription of their own it replaces the
    /// paywall.
    private var joinScreen: some View {
        PairingJoinView(
            viewModel: pairingJoinViewModel,
            code: pendingJoinInviteCode,
            session: viewModel.currentSession,
            replacesPaywall: viewModel.state == .limitedAuthenticated,
            joinCodeSubmission: joinCodeSubmission,
            onAccepted: inviteAccepted,
            onForgetCode: { pendingJoinInviteCode = nil },
            onSignOut: signOut,
            onDeleteAccount: deleteAccount
        )
    }

    private var pairedScaffold: some View {
        ZStack {
            if viewModel.isPairingCelebrationPresented {
                pairingCelebration
                    .transition(
                        .asymmetric(
                            insertion: .opacity,
                            removal: reduceMotion ? .opacity : .scale(scale: 0.96).combined(with: .opacity)
                        )
                    )
            } else {
                if !viewModel.isFirstDayPresented {
                    mainTabs
                        .transition(
                            .asymmetric(
                                insertion: reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity),
                                removal: .opacity
                            )
                        )
                }
                if showsFirstDay {
                    postPairingSequence
                        .transition(.opacity)
                        .zIndex(1)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.paeoniaBackgroundPrimary)
        .animation(pairedScreenAnimation, value: viewModel.isPairingCelebrationPresented)
        .animation(pairedScreenAnimation, value: viewModel.isFirstDayPresented)
        .animation(pairedScreenAnimation, value: showsFirstDay)
        // Starts loading the first day steps while the celebration plays.
        .onChange(of: postPairingContext, initial: true) { _, context in
            if let context {
                postPairingFlow.prepare(context)
            }
        }
        // A nickname set or cleared, or the partner renaming themselves: relabel the widgets.
        .onChange(of: viewModel.currentPartnerDisplayName) { _, _ in
            partnerNameChanged()
        }
        // Signed out or unpaired. Signing back in to the same couple starts over.
        .onDisappear {
            postPairingFlow.reset()
        }
    }

    /// The first day sequence is up. After "Answer now" it stays over the tabs until they
    /// have opened today's question in its place, so Home never shows in between.
    private var showsFirstDay: Bool {
        viewModel.isFirstDayPresented || deepLink == .firstDayAnswer
    }

    /// Who the first day sequence is for, while the celebration or the sequence is up.
    /// A reunion has no first day sequence.
    private var postPairingContext: PostPairingContext? {
        guard (viewModel.isPairingCelebrationPresented && !viewModel.isReunionCelebration)
            || viewModel.isFirstDayPresented,
              let currentUserID = viewModel.currentSession.flatMap({ UUID(uuidString: $0.id) }),
              let partnerUserID = viewModel.currentPartnerUserID,
              let coupleID = viewModel.currentActiveCoupleID
        else {
            return nil
        }
        return PostPairingContext(
            currentUserID: currentUserID,
            partnerUserID: partnerUserID,
            coupleID: coupleID
        )
    }

    private var postPairingSequence: some View {
        PostPairingFlowView(
            model: postPairingFlow,
            partnerName: partnerNameForCopy,
            currentDisplayName: viewModel.currentSession?.displayName,
            acceptedInvite: viewModel.currentRelationshipAcceptedInvite,
            onFinish: finishFirstDay
        )
    }

    private var mainTabs: some View {
        MainTabView(
            identity: mainTabIdentity,
            locationMapState: locationViewModel.mapState,
            locationViewModel: locationViewModel,
            selection: mainTabSelection,
            widgetDrawingPresented: widgetDrawingPresented,
            deepLink: deepLinkForTabs,
            actions: mainTabActions,
            dependencies: featureDependencies,
            pairingCelebrationStore: viewModel.pairingCelebrationStore,
            todaysQuestionOpenings: allowsSystemIntegrations ? TodaysQuestionOpeningStore() : nil
        )
        .environment(\.firstStepsSpotlight, permissionPrimerCoordinator.firstStepsSpotlight)
        .environment(\.launchOverlayShowing, isLaunchExperienceActive)
    }

    private var mainTabIdentity: MainTabIdentity {
        MainTabIdentity(
            currentUserID: viewModel.currentSession.flatMap { UUID(uuidString: $0.id) },
            currentDisplayName: viewModel.currentSession?.displayName,
            currentProfilePhotoAssetID: viewModel.currentProfilePhotoAssetID,
            currentCustomProfilePhotoAssetID: viewModel.currentCustomProfilePhotoAssetID,
            currentProviderProfilePhotoAssetID: viewModel.currentProviderProfilePhotoAssetID,
            partnerUserID: viewModel.currentPartnerUserID,
            partnerName: viewModel.currentPartnerName,
            partnerProfilePhotoAssetID: viewModel.currentPartnerProfilePhotoAssetID,
            coupleID: viewModel.currentActiveCoupleID,
            relationshipStartedOn: viewModel.currentRelationshipStartedOn,
            ownAccess: viewModel.currentOwnAccess,
            accessNotice: viewModel.currentAccessNotice,
            avatarDecorations: CoupleAvatarDecorations(
                own: viewModel.route.accessResolution?.snapshot.relationshipState?.ownAvatarDecoration ?? .none,
                partner: viewModel.route.accessResolution?.snapshot.relationshipState?.partnerAvatarDecoration ?? .none
            )
        )
    }

    private var mainTabActions: MainTabActions {
        MainTabActions(
            openWidgetDrawing: { viewModel.openWidgetDrawing() },
            shareLocation: { await shareLocation() },
            sentSomethingToPartner: offerPrimersAfterSharing,
            answeredFirstQuestionTogether: offerFirstDayEnding,
            refreshHome: { await refreshHomeSurfacesFromPull() },
            refreshDailyChallenge: { await viewModel.refreshFromHomePull() },
            syncAfterLocalChange: { await viewModel.syncAfterLocalChange() },
            leftRelationship: refreshPairing,
            logOut: signOut,
            isLoggingOut: viewModel.isWorking,
            deleteAccount: deleteAccount,
            updateProfile: { displayName, profilePhotoUpdate in
                await viewModel.updateCurrentProfile(
                    displayName: displayName,
                    profilePhotoUpdate: profilePhotoUpdate
                )
            },
            purchasesRestored: {
                await viewModel.refreshAfterSubscriptionChange()
            }
        )
    }

    private var pairingCelebration: some View {
        PairingCelebrationView(
            currentDisplayName: viewModel.currentSession?.displayName,
            currentProfilePhotoAssetID: viewModel.currentProfilePhotoAssetID,
            partnerDisplayName: viewModel.currentPartnerDisplayName,
            partnerProfilePhotoAssetID: viewModel.currentPartnerProfilePhotoAssetID,
            playsIntro: viewModel.pendingPairingCelebration,
            isReunion: viewModel.isReunionCelebration,
            // The prefetched gift turns the last button into the way to it. A reunion
            // goes back to Home.
            dismissTitle: viewModel.isReunionCelebration
                ? .pairingCelebrationReunionButton
                : postPairingFlow.gift == nil
                ? .pairingCelebrationGetStartedButton
                : .onboardingFirstDayGiftButton(partnerNameForCopy),
            onIntroComplete: {
                viewModel.consumePairingCelebration()
            },
            onDismiss: {
                dismissPairingCelebration()
            }
        )
        .analyticsScreen("pairing_celebration")
        .padding(.horizontal, PaeoniaSpacing.screenHorizontalPadding)
        .padding(.top, PaeoniaSpacing.screenTopSpacing)
        .padding(.bottom, PaeoniaSpacing.space16)
        // Same column as the onboarding and pairing screens just before it.
        .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    var pairedScreenAnimation: Animation? {
        reduceMotion ? nil : PaeoniaMotion.pairedScreenTransition
    }
}

extension RootView {
    /// A permission primer, the usage question or the data export is up over the app.
    var isSheetOverApp: Bool {
        permissionPrimerCoordinator.presentedPrimer != nil || usageSharingQuestionBinding.wrappedValue
            || viewModel.isShowingDataExport
    }
}
