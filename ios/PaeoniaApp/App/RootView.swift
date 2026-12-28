import Combine
import Foundation
import SwiftUI
import UIKit

/// The app root. It mounts the cold-launch intro and the shared banner,
/// routes between the signed-out, setup, pairing, paywall, and paired screens,
/// and runs app-wide work such as deep links, widget sync, and permission
/// primers. Screens live in `RootView+Screens.swift`, user actions in
/// `RootView+Actions.swift`, system integration in `RootView+System.swift`,
/// the primers in `RootView+PermissionPrimers.swift`, and the usage question
/// in `RootView+UsageSharing.swift`.
struct RootView: View {
    @State var viewModel: RootViewModel
    @State var locationViewModel: LocationMapViewModel
    @State var bannerCenter = PaeoniaBannerCenter()
    @State var isLaunchExperienceActive = true
    @State var launchContentRevealed = false
    @State var launchMapFlight = LaunchMapFlight()
    /// The overlay has faded and the Home map's flight has landed. Stays true.
    @State var isLaunchIntroComplete = false
    @State var permissionPrimerCoordinator: RootPairingPermissionPrimerCoordinator
    /// Checks and joins a partner's code. One instance serves the paywall, the
    /// invite screen and the join screen, so a code typed on either of the first
    /// two is checked once.
    @State var pairingJoinViewModel: PairingJoinViewModel
    @State var pairingHandoff = RootPairingHandoff.idle
    @State var pairingHeartIsArriving = false
    @State var pairingHeart = PairingHeartTravel()
    /// The celebration's heart opening into Us, for the person who started the couple.
    @State var usArrival = UsArrival()
    /// The first day sequence after the pairing celebration. It starts loading
    /// while the celebration plays.
    @State var postPairingFlow: PostPairingFlowModel
    /// The widget and the first question between profile setup and the paywall, for
    /// someone who signed in to start a couple.
    @State var inviterSetup = InviterSetupModel()
    /// The letter someone writes while their invitation is out. Nil in developer flows without one.
    @State var waitingLetter: WaitingLetterModel?
    @State var paywallArrival = PaywallArrivalPlayer()
    @State var pairedAppDeparture = ScreenDeparture()
    @State var hasFinishedPostLaunchWork = false
    /// The running foreground pass. A second activation while it runs is
    /// skipped instead of starting an overlapping pass.
    @State var foregroundActivationTask: Task<Void, Never>?
    @State var isRecoveringInvite = false
    /// The notice about a streak payment that was not used, for someone without Us.
    @State var unusedStreakPayment: UnusedStreakPayment?
    /// A permission primer appeared since the app last came to the front. Only
    /// one is offered per visit; the flag resets when the app goes to the background.
    @State var primerShownThisVisit = false
    /// The invite screen's first question or the letter is open. A partner who joins meanwhile
    /// waits on the invite screen until it closes, then the celebration plays.
    @State var inviterTask: InviterTask?
    /// The paired person's answer to "Help us improve Paeonia?".
    @State var usageSharing = UsageSharingModel()
    /// The usage statistics question is showing. It takes a primer's turn.
    @State var isUsageQuestionPresented = false
    @Binding var deepLink: PaeoniaDeepLink?
    @Binding var inviteDelivery: PairingInviteDelivery
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) var voiceOverEnabled
    @Environment(\.openURL) var openURL
    @Environment(\.scenePhase) var scenePhase
    let appleSignInProvider: any AppleSignInProviding
    let widgetCanvasSync: any WidgetCanvasSyncing
    let pushAuthorization: any PushAuthorizationProviding
    let widgetPushRegistration: any WidgetPushRegistering
    let partnerAvatarSharing: (any PartnerAvatarSharing)?
    let featureDependencies: RootFeatureDependencies
    let allowsSystemIntegrations: Bool
    /// Lets the first screen's entrance animation settle before sync, widget, avatar,
    /// and APNs warm-up begin. None of this work is required to choose the route.
    static let postLaunchWorkDelay: Duration = .milliseconds(700)

    /// `viewModel` and `locationViewModel` should be created once by the owner
    /// (see `PaeoniaApp`). The defaults build new ones, and this initializer runs
    /// on every parent update, so only previews and tests should rely on them.
    @MainActor
    init(
        deepLink: Binding<PaeoniaDeepLink?> = .constant(nil),
        inviteDelivery: Binding<PairingInviteDelivery> = .constant(PairingInviteDelivery()),
        viewModel: RootViewModel? = nil,
        locationViewModel: LocationMapViewModel? = nil,
        appleSignInProvider: (any AppleSignInProviding)? = nil,
        widgetCanvasSync: (any WidgetCanvasSyncing)? = nil,
        pushAuthorization: (any PushAuthorizationProviding)? = nil,
        pushPermissionPrimerStore: (any PushPermissionPrimerPersisting)? = nil,
        locationSharingPrimerStore: (any LocationSharingPrimerPersisting)? = nil,
        widgetPushRegistration: (any WidgetPushRegistering)? = nil,
        partnerAvatarSharing: (any PartnerAvatarSharing)? = nil,
        featureDependencies: RootFeatureDependencies? = nil,
        allowsSystemIntegrations: Bool = true
    ) {
        let resolvedViewModel = viewModel ?? RootViewModel()
        _viewModel = State(initialValue: resolvedViewModel)
        _locationViewModel = State(initialValue: locationViewModel ?? LocationMapViewModel())
        _permissionPrimerCoordinator = State(
            initialValue: RootPairingPermissionPrimerCoordinator(
                pushPrimerStore: pushPermissionPrimerStore
                    ?? UserDefaultsPushPermissionPrimerStore(),
                locationPrimerStore: locationSharingPrimerStore
                    ?? UserDefaultsLocationSharingPrimerStore()
            )
        )
        _pairingJoinViewModel = State(
            initialValue: featureDependencies?.pairingJoinViewModel ?? PairingJoinViewModel()
        )
        _postPairingFlow = State(
            initialValue: PostPairingFlowModel(
                store: resolvedViewModel.pairingCelebrationStore,
                drawingViewModel: featureDependencies?.widgetDrawingViewModel
            )
        )
        _waitingLetter = State(initialValue: Self.waitingLetter(featureDependencies, isLive: allowsSystemIntegrations))
        _deepLink = deepLink
        _inviteDelivery = inviteDelivery
        self.appleSignInProvider = appleSignInProvider ?? AppleSignInService()
        self.widgetCanvasSync = widgetCanvasSync ?? WidgetCanvasSyncServiceFactory.makeDefault()
        self.pushAuthorization = pushAuthorization ?? PushAuthorizationService()
        self.widgetPushRegistration = widgetPushRegistration ?? WidgetPushRegistrationServiceFactory.makeDefault()
        self.partnerAvatarSharing = partnerAvatarSharing ?? PartnerAvatarSharingServiceFactory.shared
        self.featureDependencies = featureDependencies ?? RootFeatureDependencies()
        self.allowsSystemIntegrations = allowsSystemIntegrations
    }

    var body: some View {
        followingRootBanners(on: presentingFirstDayEnding(on:
            presentingWhileClosedQuestion(on: followingWaitingLetter(on: rootContent))))
            .environment(bannerCenter)
            .environment(\.noticeHost, bannerCenter)
            .environment(\.supportUserID, viewModel.currentSession.flatMap { UUID(uuidString: $0.id) })
            // Developer flows skip the usage question and switch.
            .environment(allowsSystemIntegrations ? usageSharing : nil)
            .task {
                locationViewModel.setLocalChangeSyncHandler {
                    await viewModel.syncAfterLocalChange()
                }
                await viewModel.start(deferringSyncUntilLaunchCompletes: true)
            }
            .task(id: isLaunchIntroComplete) {
                await runPostLaunchWork()
            }
            .onChange(of: !isLaunchExperienceActive && !launchMapFlight.isPlaying) { _, isSettled in
                if isSettled { isLaunchIntroComplete = true }
            }
            .preferredColorScheme(.dark)
            // Handle deep links from an async task (fires on appear and whenever
            // the link changes) so navigation state is never mutated
            // synchronously during a view update.
            .task(id: deepLinkDelivery) {
                handleDeepLink(deepLink)
            }
            .task(id: locationIdentity) {
                await locationViewModel.configure(identity: locationIdentity)
            }
            // A local snapshot paints immediately. Once the paired surface is
            // stable, wait for the server-backed read model, then republish it
            // into the view model so location consent survives privacy purges,
            // sign-out/sign-in, reinstall, and ordinary app restarts.
            .task(id: stablePairedLocationIdentity) {
                guard let stableIdentity = stablePairedLocationIdentity else {
                    return
                }
                await restorePairedLocationPresentation(for: stableIdentity)
            }
            .onChange(of: viewModel.currentSession?.id, initial: true) { previousUserID, userID in
                if previousUserID != userID { bannerCenter.resetForSessionChange(signedOut: userID == nil) }
                sessionChanged(from: previousUserID, to: userID)
            }
            .task(id: partnerAvatarIdentity) {
                await stagePartnerAvatar(partnerAvatarIdentity)
            }
            .task(id: [usageAnswerUserID, usageSharingUserID]) {
                guard allowsSystemIntegrations else {
                    return
                }
                await usageSharing.follow(usageAnswerUserID, counts: usageSharingUserID != nil)
            }
            .onReceive(
                NotificationCenter.default.publisher(for: .paeoniaOperationTimeAhead).receive(on: DispatchQueue.main)
            ) { _ in
                guard allowsSystemIntegrations, viewModel.currentSession != nil else { return }
                bannerCenter.showClockWarning(String(localized: .encryptionDeliveryCheckClock))
            }
            .onReceive(NotificationCenter.default.publisher(for: .paeoniaSubscriptionDidUpdate)) { _ in
                guard allowsSystemIntegrations else {
                    return
                }
                subscriptionChanged()
            }
            // A notification arrived while the app is open: the delegate
            // suppressed the system banner and relayed it here for the in-app one.
            .onChange(of: PaeoniaNotificationRouter.shared.pendingForegroundNotice) { _, notice in
                showForegroundNotice(notice)
            }
            .onChange(of: viewModel.state) { previous, state in
                stateChanged(to: state)
                // The couple has a subscription again, so a streak payment that waited for one counts now.
                if allowsSystemIntegrations, previous == .pairedPaywalled, state == .paired {
                    Task { await PaeoniaStoreKitService.shared.recoverPendingStreakRestores() }
                }
            }
            .onChange(of: locationUpdateInputs, initial: true) { _, inputs in
                locationUpdateInputsChanged(to: inputs)
            }
            .onChange(of: callQuickActionInputs, initial: true) { _, inputs in
                callQuickActionInputsChanged(to: inputs)
            }
            .onChange(of: pendingJoinInvite) { _, invite in
                if invite == nil { pairingJoinViewModel.clearCheckedCode() }
            }
            .onChange(of: inviteFeedback, initial: true) { _, feedback in
                if let feedback { respondToInvite(feedback) }
            }
            .onChange(of: scenePhase) { oldPhase, phase in
                if phase == .background {
                    primerShownThisVisit = false
                }
                // The Lock Screen widgets come into view as the app leaves, so
                // one reload here picks up everything that changed while it was open.
                // WidgetKit can hold a reload the app asked for in the background for
                // half an hour, and the drawing widget then kept an older picture. A reload from the
                // app in front goes ahead at once.
                if oldPhase == .active, phase == .inactive, allowsSystemIntegrations {
                    WidgetTimelineReloads.reload([PaeoniaAppGroup.widgetKind])
                    LockScreenWidgetReloader.reload()
                }
                // A no given on another phone stops counting here too.
                if phase == .active, allowsSystemIntegrations {
                    NetworkReconnectSignal.shared.notifyForegrounded()
                    Task {
                        await usageSharing.refresh()
                    }
                }
                guard phase == .active, isLaunchIntroComplete else {
                    return
                }
                runForegroundActivation()
            }
            .paeoniaBanner(bannerCenter, isRoot: true) {
                // Tapping a partner-update notice opens the drawing screen, the
                // same destination the notification tap routes to.
                viewModel.openWidgetDrawing()
            }
            .alert(
                Text(.authDeleteAccountAppleManualTitle),
                isPresented: manualAppleRevocationBinding
            ) {
                manualAppleRevocationActions
            } message: {
                Text(.authDeleteAccountAppleManualMessage)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if let notificationOffer {
                    permissionPrimerSheet(notificationOffer)
                }
            }
            .sheet(item: pairingPermissionPrimerBinding) { primer in
                permissionPrimerSheet(primer)
            }
    }

    @ViewBuilder
    private var manualAppleRevocationActions: some View {
        Button {
            viewModel.dismissManualAppleRevocation()
            if let url = URL(string: "https://account.apple.com/") {
                openURL(url)
            }
        } label: {
            Text(.authDeleteAccountAppleManualOpenButton)
        }

        Button(role: .cancel) {
            viewModel.dismissManualAppleRevocation()
        } label: {
            Text(.authDeleteAccountAppleManualDoneButton)
        }
    }

    private var manualAppleRevocationBinding: Binding<Bool> {
        Binding(
            get: { viewModel.requiresManualAppleRevocation },
            set: { isPresented in
                if !isPresented {
                    viewModel.dismissManualAppleRevocation()
                }
            }
        )
    }

    private var rootContent: some View {
        // Give the overlay one host while the encryption check gives way to the app.
        ZStack {
            protectedContent
                .environment(\.launchContentRevealed, launchContentRevealed)
                .environment(\.launchIntroComplete, isLaunchIntroComplete)
                .environment(launchMapFlight)
                // Home's map credit waits under the sheets the root opens over the app.
                .environment(\.homeIsCovered, isSheetOverApp)
        }
        .overlayPreferenceValue(LaunchScreenPending.self) { pending in
            if isLaunchExperienceActive {
                LaunchExperienceView(
                    contentReady: viewModel.state != .launching && !pending,
                    onRevealContent: { launchContentRevealed = true },
                    onFinished: { isLaunchExperienceActive = false }
                )
                .transition(.identity)
            }
        }
        .sheet(isPresented: usageSharingQuestionBinding) {
            UsageSharingQuestionView(onAnswer: answerUsageQuestion)
        }
    }
}

extension RootView {
    var widgetDrawingPresented: Binding<Bool> {
        Binding(
            get: {
                viewModel.isShowingWidgetDrawing
            },
            set: { isPresented in
                if !isPresented {
                    viewModel.dismissPresentedDestination()
                }
            }
        )
    }

    var mainTabSelection: Binding<MainTab> {
        Binding(
            get: { viewModel.selectedMainTab },
            set: { viewModel.selectMainTab($0) }
        )
    }
}

#Preview {
    RootView()
}
