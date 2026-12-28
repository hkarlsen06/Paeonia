import SwiftUI

/// The screens between sign-in and the paired app.
enum RootFramedScreen: Hashable {
    case onboarding
    /// The first drawing, the widget and the first question before the paywall, for a new
    /// account without a partner.
    case inviterSetup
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
    /// only the content changes. The drawing step before the paywall fills the screen, so
    /// its canvas sits over the frame (`InviterSetupDrawingStage`). A fade only, so Reduce
    /// Motion needs no branch. Under the launch overlay the first screen appears whole
    /// instead, so it is all there when the overlay fades.
    var routedRootContent: some View {
        ZStack {
            if let framedScreen {
                InviterSetupDrawingStage(model: inviterSetup, isActive: framedScreen == .inviterSetup) {
                    PaeoniaScreenFrame(progress: onboardingProgress(framedScreen)) {
                        framedContent(framedScreen)
                            .id(framedScreen)
                            .transition(.opacity)
                    }
                }
                .paywallArrivalStage(paywallArrival)
                .transition(.opacity)
            } else {
                unframedContent
                    .transition(.opacity)
            }
        }
        .animation(routeAnimation, value: framedScreen.map(Route.framed) ?? .unframed(viewModel.state))
        .onChange(of: paywallArrivalInput, initial: true) { _, input in
            paywallArrival.observe(input)
        }
        .task(id: viewModel.state == .paired) {
            await pairedAppDeparture.follow(isCurrent: viewModel.state == .paired)
        }
        // A join link or a restore request takes the invite screen away with what was open over it.
        .onChange(of: framedScreen) { _, screen in
            if screen != .pairing { inviterTask = nil }
        }
        .sheet(isPresented: $isRecoveringInvite) {
            PairingCodeEntrySheet(
                title: .pairingCodeEntryTitle,
                submitTitle: .pairingCodeEntrySubmit,
                submission: recoverySubmission,
                recovering: true
            )
        }
        .sheet(isPresented: $viewModel.isShowingDataExport) {
            DataExportScreen()
        }
        .modifier(UnusedStreakPaymentNotice(
            service: PaeoniaStoreKitService.shared,
            isInFront: isOnScreenWithoutUs,
            isCovered: { PaeoniaAppWindow.isCovered },
            shown: $unusedStreakPayment
        ))
        .onChange(of: CallStartRequests.shared.waiting != nil && meetsScreenWithoutCalls, initial: true) { _, drops in
            if drops { CallStartRequests.shared.drop(because: "the app shows a screen without calls") }
        }
        // A call start request that still waits must not ring when the app comes back.
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { CallStartRequests.shared.drop(because: "the app went to the background") }
        }
    }

    /// Someone signed in who has no Us, such as after a breakup. `MainTabView` shows the notice on Us.
    private var isOnScreenWithoutUs: Bool {
        guard allowsSystemIntegrations, isLaunchIntroComplete, scenePhase == .active, !AppLockModel.shared.isCovering
        else { return false }
        return switch viewModel.state {
        case .limitedAuthenticated, .unpaired, .invitePending, .pairedPaywalled: true
        case .launching, .unauthenticated, .onboarding, .paired, .relationshipEndedNotice, .accountClosed,
             .deletingAccount: false
        }
    }

    /// The launch has finished on a screen other than the paired app, such as sign-in, pairing or
    /// the paywall. A call start request that waits is dropped there, so it never rings once the
    /// person gets through.
    private var meetsScreenWithoutCalls: Bool {
        viewModel.state != .launching && !(viewModel.state == .paired && framedScreen == nil)
    }

    // A saved invite can change the framed screen without changing the account state.
    // An account update that keeps the same screen should leave its layout alone.
    private enum Route: Equatable {
        case framed(RootFramedScreen)
        case unframed(AppState)
    }

    private var routeAnimation: Animation? {
        // Under the launch overlay only the animation goes. A view keeps the transition it came in
        // with, so an `.identity` here also cut the join screen away once the couple was paired.
        guard !isLaunchExperienceActive else { return nil }
        if !reduceMotion, pairingHeart.trip != nil, viewModel.isPairingCelebrationPresented,
           scenePhase == .active, !AppLockModel.shared.isCovering {
            return PairingHeartTravel.dissolve
        }
        return reduceMotion ? PaeoniaMotion.buttonPress : PaeoniaMotion.stateChange
    }

    var framedScreen: RootFramedScreen? {
        // The partner joined while the inviter was answering. The invite screen stays
        // until the answers close, so they aren't cut off.
        if viewModel.state == .paired, inviterTask != nil {
            return .pairing
        }

        // The answer to a former partner comes before anything else the invite screen offers.
        if viewModel.state == .unpaired || viewModel.state == .invitePending, viewModel.currentRestoreRequest != nil {
            return .restoreRequest
        }

        // A partner's code takes the place of the paywall and the invite screen.
        if PendingJoinInviteFlowResolver().shouldPresentInviteAcceptance(
            for: viewModel.state,
            pendingInviteCode: pendingJoinInvite?.code
        ) {
            return .join
        }

        // A new account without a partner makes the first drawing, adds the widget and
        // answers the first question before the paywall or the invite screen.
        if viewModel.state == .limitedAuthenticated || viewModel.state == .unpaired
            || viewModel.state == .invitePending,
            viewModel.welcomeFlow.inviterSetupIsDue(for: viewModel.currentSession?.id) {
            return .inviterSetup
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
        case .inviterSetup:
            inviterSetup.onboardingStage
        case .paywall:
            // The paired paywall is not part of onboarding.
            viewModel.state == .limitedAuthenticated ? .access : nil
        case .join:
            .access
        case .pairing:
            viewModel.state == .paired ? nil : .invite
        case .restoreRequest, .relationshipEnded, .accountClosed, .deletingAccount:
            nil
        }
        guard let stage else {
            return nil
        }
        return OnboardingProgress.fraction(
            path: pendingJoinInvite == nil ? .starting : .joining,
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
                onCompleteOnboarding: completeOnboarding,
                onSignOut: signOut,
                onDeleteAccount: deleteAccount
            )
        case .inviterSetup:
            inviterSetupScreen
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

    @ViewBuilder
    private var unframedContent: some View {
        switch viewModel.state {
        case .unauthenticated:
            welcomeScreen
                .transition(.opacity)
        case .paired:
            RemovedOnceItLeaves(departure: pairedAppDeparture, isCurrent: { viewModel.state == .paired }) {
                pairedScaffold
            }
                .transition(.opacity)
        default:
            // Only seen under the cold-launch overlay.
            Color.paeoniaBackgroundPrimary
                .ignoresSafeArea()
                .transition(.opacity)
        }
    }

    private var welcomeScreen: some View {
        WelcomeFlowView(
            model: viewModel.welcomeFlow,
            isWorking: viewModel.isWorking,
            signingInWith: viewModel.signingInWith,
            pendingInvite: pendingJoinInvite,
            onAppleSignIn: signInWithApple,
            onGoogleSignIn: signInWithGoogle,
            onSendEmailCode: viewModel.sendEmailSignInCode(to:),
            onVerifyEmailCode: viewModel.signInWithEmailCode,
            onSubmitInviteCode: { pendingJoinInvite = $0 },
            onForgetInviteCode: { pendingJoinInvite = nil }
        )
    }

    private var pairedScaffold: some View {
        ZStack {
            // Us is built behind the inviter's settled celebration (`UsArrival`).
            if !viewModel.isPairingCelebrationPresented || usArrival.coversTabs, !viewModel.isFirstDayPresented {
                // The reverse of the celebration's exit, so Us comes forward as it recedes.
                // After onboarding a joiner's Us only fades in, with the things to try in place
                // (`revealedAfterPassThrough`). A scale moves the tab bar and the cards.
                mainTabs
                    .transition(
                        .asymmetric(
                            insertion: reduceMotion || landsOnFirstSteps
                                ? .opacity : .scale(scale: 0.98).combined(with: .opacity),
                            removal: .opacity
                        )
                    )
            }
            if let link = usArrival.link, usArrival.isHolding {
                UsArrivalCover(arrival: usArrival, link: link)
                    .transition(.identity)
            }
            if !viewModel.isPairingCelebrationPresented, showsFirstDay {
                postPairingSequence
                    .transition(.opacity)
                    .zIndex(1)
            }
            if viewModel.isPairingCelebrationPresented {
                pairingCelebration
                    .transition(
                        .asymmetric(
                            insertion: .opacity,
                            removal: reduceMotion ? .opacity : .scale(scale: 0.96).combined(with: .opacity)
                        )
                    )
                    // Whatever follows comes in over it.
                    .zIndex(-1)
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

    private var landsOnFirstSteps: Bool {
        permissionPrimerCoordinator.firstStepsSpotlight?.isPending == true
    }

    /// The first day sequence is up. Once it ends it stays over the tabs until they have
    /// opened today's question in its place, so Home never shows in between.
    private var showsFirstDay: Bool {
        viewModel.isFirstDayPresented || deepLink == .firstDayAnswer
    }

    /// A pairing celebration, before or after the keys open, or the first day sequence is up.
    var showsPairingOnboarding: Bool {
        viewModel.isPairingCelebrationPresented || showsFirstDay
    }

    /// Who the first day sequence is for, while the celebration that leads to it or the
    /// sequence is up. Nil for the person who started the couple and for a reunion,
    /// which have no first day sequence.
    var postPairingContext: PostPairingContext? {
        guard (viewModel.isPairingCelebrationPresented && viewModel.celebrationLeadsToFirstDay)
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
            onFinish: endFirstDaySequence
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
            todaysQuestionOpenings: allowsSystemIntegrations ? TodaysQuestionOpeningStore() : nil,
            opensUnderLaunchScreen: isLaunchExperienceActive
        )
        .environment(\.firstStepsSpotlight, permissionPrimerCoordinator.firstStepsSpotlight)
        .environment(\.launchOverlayShowing, isLaunchExperienceActive)
        // Behind the celebration the tabs wait as they do under the launch screen.
        .environment(\.launchContentRevealed, launchContentRevealed && !usArrival.coversTabs)
        .environment(\.launchIntroComplete, isLaunchIntroComplete && !usArrival.coversTabs)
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
            firstDayQuestionClosed: { viewModel.firstDayQuestionClosed() },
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
            partnerPhotoStandIn: pairingJoinViewModel.invitationPhoto(of: viewModel.currentPartnerUserID),
            playsIntro: viewModel.pendingPairingCelebration,
            continuingHeart: pairingHeart.trip != nil || (pairingHandoff != .idle && !viewModel.isReunionCelebration),
            isReunion: viewModel.isReunionCelebration,
            dismissTitle: celebrationDismissTitle,
            onIntroComplete: {
                viewModel.consumePairingCelebration()
            },
            onSettled: prepareUs,
            onDismiss: {
                dismissPairingCelebration()
            }
        )
        .analyticsScreen("pairing_celebration")
        .pairingCelebrationColumn()
    }

    /// The celebration's last button. The prefetched gift turns it into the way to
    /// the gift. A reunion goes back to Home. A partner's phone that is locked shares
    /// their name with the gift once it opens, so until then the gift has no name.
    var celebrationDismissTitle: LocalizedStringResource {
        if viewModel.isReunionCelebration { return .pairingCelebrationReunionButton }
        guard postPairingFlow.gift != nil || postPairingFlow.isGiftExpected else {
            return .pairingCelebrationGetStartedButton
        }
        return viewModel.currentPartnerDisplayName?.trimmedNonEmpty
            .map { .onboardingFirstDayGiftButton($0) } ?? .homeGiftReview
    }

    var pairedScreenAnimation: Animation? {
        // `UsArrival` has its own way in, over a celebration that has already emptied.
        reduceMotion || usArrival.isActive ? nil : PaeoniaMotion.pairedScreenTransition
    }
}

extension RootView {
    /// A permission primer, the usage question, the data export or the waiting letter is up over
    /// the app.
    var isSheetOverApp: Bool {
        permissionPrimerCoordinator.presentedPrimer != nil || usageSharingQuestionBinding.wrappedValue
            || viewModel.isShowingDataExport || waitingLetter?.isGiving == true
    }
}
