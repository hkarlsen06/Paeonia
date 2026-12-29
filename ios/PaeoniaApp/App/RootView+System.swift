import AppIntents
import SwiftUI
import UIKit

/// App-wide system work: post-launch warm-up, foreground passes, deep links,
/// widget sync, push registration, and banners.
extension RootView {
    /// Runs once the cold-launch intro has finished. None of this work chooses
    /// the first screen, so it waits for the entrance animation to settle.
    func runPostLaunchWork() async {
        guard isLaunchIntroComplete else { return }

        do {
            try await Task.sleep(for: Self.postLaunchWorkDelay)
        } catch {
            return
        }

        guard !Task.isCancelled else { return }
        registerForRemoteNotificationsIfSignedIn(viewModel.currentSession?.id)
        await viewModel.finishDeferredLaunchStartup()
        hasFinishedPostLaunchWork = true
        await performWidgetSyncIfPaired(viewModel.state)
        if allowsSystemIntegrations, let userID = viewModel.currentSession.flatMap({ UUID(uuidString: $0.id) }) {
            await OutgoingMediaSweep.run(ownerUserID: userID)
        }
    }

    /// One pass per activation. Our location refresh runs next to the
    /// foreground sync, so new content never waits on a GPS fix. The map
    /// follows store changes itself, and `WidgetCanvasLiveFeed` pulls the
    /// partner's widget drawing, so the widget pass only sends a drawing that
    /// is still waiting. Quickly leaving and returning to the app while a pass
    /// runs does not start a second one.
    func runForegroundActivation() {
        // Re-arm APNs so a rotated token reaches registration; the fingerprint
        // gate drops the request when nothing changed.
        registerForRemoteNotificationsIfSignedIn(viewModel.currentSession?.id)

        guard foregroundActivationTask == nil else {
            return
        }

        foregroundActivationTask = Task {
            defer { foregroundActivationTask = nil }
            guard mayPresentProtectedContent else {
                // Privacy withdrawals must still reach the server during recovery.
                await viewModel.refreshAfterForegroundActivation()
                return
            }
            async let locationRefresh: Void = locationViewModel.refreshOwnLocationIfSharingEnabled(
                source: .foregroundOpen,
                mayPromptForAuthorization: false
            )
            async let widgetSync: Void = performWidgetSyncIfPaired(
                viewModel.state,
                syncsCanvas: WidgetPendingUploadStore.shared.hasPending
            )
            await LiveActivityTokenService.shared.foregrounded(signedIn: viewModel.route != .signedOut)
            await viewModel.refreshAfterForegroundActivation()
            await SignInMethodsServerSync.retryIfPending()
            _ = await (locationRefresh, widgetSync)
            await reportMemberStatus()
        }
    }

    /// The battery for the partner. Battery changes while the app is open report themselves from now on.
    private func reportMemberStatus() async {
        let identity = locationViewModel.identity
        guard allowsSystemIntegrations, mayPresentProtectedContent,
              identity.currentUserID != nil, identity.coupleID != nil else {
            return
        }
        MemberStatusReporter.shared.watchBattery()
        await MemberStatusReporter.shared.reportBattery()
    }

    /// A notification tap or link that arrives while the app is locked waits for
    /// the unlock. Handling it again when the lock opens routes it then.
    var isHeldByAppLock: Bool {
        !mayReadProtectedContent || (allowsSystemIntegrations && AppLockModel.shared.isLocked)
    }

    /// The link the tabs see. Nothing while the lock is closed, so the tabs open
    /// it only after the unlock.
    var deepLinkForTabs: Binding<PaeoniaDeepLink?> {
        Binding(
            // A link waits until Us shows. Opened behind the celebration or the give screen, it
            // would cover one and never show under the other.
            get: { isHeldByAppLock || usArrival.coversTabs || waitingLetter?.isGiving == true ? nil : deepLink },
            set: { deepLink = $0 }
        )
    }

    var deepLinkDelivery: DeepLinkDelivery {
        DeepLinkDelivery(
            link: UnsavedForms.shared.linkToOpen(deepLink), isHeldByAppLock: isHeldByAppLock,
            isRouteKnown: viewModel.state != .launching)
    }

    /// Changes when a link arrives, the form it waits for closes or the lock opens, which restarts
    /// the handling task.
    struct DeepLinkDelivery: Equatable {
        /// Nil while a link waits for a form with unsaved words.
        let link: PaeoniaDeepLink?
        let isHeldByAppLock: Bool
        /// The launch has finished, so links that need to know the sign-in state can be handled.
        let isRouteKnown: Bool
    }

    @MainActor
    func handleDeepLink(_ deepLink: PaeoniaDeepLink?) {
        guard let deepLink, !isHeldByAppLock else {
            return
        }

        switch deepLink {
        case .widgetDrawing:
            viewModel.openWidgetDrawing()
            self.deepLink = nil
        case .dailyReveal, .dailyToday, .dailyChat, .gameChat, .coupleChat, .topics, .topic:
            selectTabForDeepLink(.questions)
        case .memories, .memory, .memoryPhoto, .newMemory:
            selectTabForDeepLink(.memories)
        case .search, .call, .topicRoundPicker, .topicRound:
            // Search, the call screen and live topic rounds open over the tab that is showing.
            selectTabForDeepLink(viewModel.selectedMainTab)
        case .game, .gamesHub:
            selectTabForDeepLink(.games)
        case .camera:
            selectTabForDeepLink(.camera)
        case .streak, .stories, .story, .us, .dates, .firstDayAnswer, .mail, .recap:
            selectTabForDeepLink(.us)
        case .subscription, .dataExport, .problemReports:
            openAccountLink(deepLink)
        }
    }

    /// App Store subscription management, the data download screen, or Report a problem on the You page, which is on Us.
    @MainActor
    private func openAccountLink(_ deepLink: PaeoniaDeepLink) {
        switch deepLink {
        case .subscription:
            openURL(PaeoniaDeepLink.appStoreSubscriptionsURL)
            self.deepLink = nil
        case .problemReports:
            selectTabForDeepLink(.us)
        default:
            openDataExport()
        }
    }

    /// Opens the data download screen over whatever is showing, since it works with or without a
    /// subscription. A link that arrives during launch waits until the sign-in state is known.
    @MainActor
    private func openDataExport() {
        switch viewModel.state {
        case .launching:
            return
        case .unauthenticated, .accountClosed, .deletingAccount:
            break
        default:
            viewModel.isShowingDataExport = true
        }
        deepLink = nil
    }

    /// Paired tab links are finished by `MainTabView`. A link that arrives
    /// before the route is known waits for it; any other route drops it.
    private func selectTabForDeepLink(_ tab: MainTab) {
        switch viewModel.state {
        case .paired, .launching:
            viewModel.selectMainTab(tab)
        default:
            deepLink = nil
        }
    }

    /// The name this person sees for their partner changed, either because they set or cleared a
    /// nickname or because the partner renamed themselves. Saves the new name for the widgets,
    /// relabels the drawing the Home Screen widget shows, rebuilds the Lock Screen widgets, and
    /// updates Siri's App Shortcut parameters so Siri learns the new name.
    func partnerNameChanged() {
        guard allowsSystemIntegrations, viewModel.state == .paired else {
            return
        }
        syncWidgetIfPaired(viewModel.state)
        LockScreenWidgetReloader.reload()
        updateAppShortcutParameters(for: viewModel.state)
    }

    func updateAppShortcutParameters(for state: AppState) {
        guard allowsSystemIntegrations, state != .launching else {
            return
        }
        if #available(iOS 27.3, *) {
            PaeoniaChatShortcuts.updateAppShortcutParameters()
        }
    }

    /// Pulls the partner's latest drawing (and our own latest) into the widget
    /// and in-app canvas whenever we're paired and the app comes forward.
    func syncWidgetIfPaired(_ state: AppState) {
        Task { await performWidgetSyncIfPaired(state) }
    }

    /// Awaitable core of the widget sync, so pull-to-refresh can keep its spinner
    /// up until the partner's drawing and avatar are staged. A privacy purge can
    /// start while the state is still `.paired`. Nothing about the partner is
    /// written while one runs, or after one started during the sync.
    /// `syncsCanvas` false only saves the names and stages the avatar. The canvas
    /// service reloads the widget itself when it saves a new drawing.
    func performWidgetSyncIfPaired(_ state: AppState, syncsCanvas: Bool = true) async {
        guard allowsSystemIntegrations, mayPresentProtectedContent,
              state == .paired, viewModel.inFlightAccessPrivacyPurge == nil else {
            return
        }

        let identity = WidgetSyncIdentity(
            currentUserID: viewModel.currentSession.flatMap { UUID(uuidString: $0.id) },
            currentDisplayName: viewModel.currentSession?.displayName,
            partnerDisplayName: viewModel.currentPartnerDisplayName
        )
        // Persist only the id. A foreground refresh can use in-memory names.
        WidgetSyncIdentityStore.shared.save(identity)
        if syncsCanvas {
            async let details: Void = WidgetDetailsPublisher.shared.refresh()
            await widgetCanvasSync.sync(identity: identity)
            await details
        }
        guard mayPresentProtectedContent, viewModel.state == .paired, viewModel.inFlightAccessPrivacyPurge == nil else {
            return
        }
        // Only a foreground banner can use this protected thumbnail.
        await partnerAvatarSharing?.cachePartnerAvatar(assetID: viewModel.currentPartnerProfilePhotoAssetID)
    }

    /// The partner photo that alerts and in-app banners show. A new photo, or the
    /// partner removing theirs, changes it while the app is open.
    var partnerAvatarIdentity: PartnerAvatarIdentity? {
        guard allowsSystemIntegrations, mayPresentProtectedContent, viewModel.state == .paired,
              let coupleID = viewModel.currentActiveCoupleID
        else {
            return nil
        }

        return PartnerAvatarIdentity(coupleID: coupleID, assetID: viewModel.currentPartnerProfilePhotoAssetID)
    }

    /// Stages the partner's photo for alerts and banners, and tries again after a
    /// failed download until it is staged or the photo changes.
    func stagePartnerAvatar(_ identity: PartnerAvatarIdentity?) async {
        guard let identity, let partnerAvatarSharing else {
            return
        }

        _ = await ProfilePhotoRetry.load { () async -> Bool? in
            // Nothing about the partner is written while a privacy purge runs.
            guard viewModel.inFlightAccessPrivacyPurge == nil else {
                return true
            }
            return await partnerAvatarSharing.cachePartnerAvatar(assetID: identity.assetID) ? true : nil
        }
    }

    func registerForRemoteNotificationsIfSignedIn(_ sessionID: String?) {
        guard allowsSystemIntegrations, sessionID != nil else {
            return
        }

        UIApplication.shared.registerForRemoteNotifications()
        LiveActivityTokenService.shared.start()
        Task {
            await widgetPushRegistration.registerCurrentWidgetPushToken()
        }
    }

    /// Pull-to-refresh on Home after the Daily Challenge refresh has run: refreshes
    /// shared local surfaces and widget sync without delaying the challenge rollover.
    func refreshHomeSurfacesFromPull() async {
        guard mayPresentProtectedContent else { return }
        async let locationRefresh: Void = locationViewModel.refreshOwnLocationIfSharingEnabled(
            source: .manualRefresh,
            mayPromptForAuthorization: false
        )
        await performWidgetSyncIfPaired(viewModel.state)
        await locationRefresh
    }

    func showForegroundNotice(_ notice: PaeoniaForegroundNotice?) {
        guard let notice else {
            return
        }
        // The celebration and the first day sequence show the partner's news themselves, and a
        // banner there would cover their buttons.
        guard mayPresentProtectedContent, viewModel.inFlightAccessPrivacyPurge == nil,
              viewModel.currentSession != nil, !showsPairingOnboarding else {
            PaeoniaNotificationRouter.shared.consumeForegroundNotice()
            return
        }

        var banner = PaeoniaBannerContent.info(
            title: notice.title,
            message: notice.message,
            gameKind: notice.deepLink?.bannerGameKind,
            imageData: notice.showsPartnerAvatar ? PaeoniaAppGroup.partnerAvatarData() : nil,
            systemImage: notice.deepLink?.bannerSystemImage,
            action: notice.deepLink.map { deepLink in
                { PaeoniaNotificationRouter.shared.route(deepLink) }
            }
        )
        banner.deepLink = notice.deepLink
        bannerCenter.showNews(banner)
        PaeoniaNotificationRouter.shared.consumeForegroundNotice()
    }

    func followingRootBanners(on content: some View) -> some View {
        content
            .onChange(of: viewModel.notice) { _, notice in
                showBanner(for: notice)
            }
            .onChange(of: locationViewModel.notice) { _, notice in
                showBanner(for: notice)
            }
            .onChange(of: locationViewModel.authorizationState) { _, authorization in
                if authorization == .authorized { bannerCenter.dismiss(for: .locationPermission) }
            }
            .onChange(of: LiveConvexConnection.shared.connectionState) { _, state in
                if state == .connected { bannerCenter.networkRestored() }
            }
            .onChange(of: mayPresentProtectedContent ? viewModel.currentPartnerDisplayName : nil, initial: true) {
                PaeoniaNotificationRouter.shared.partnerName = $1
                if allowsSystemIntegrations { PartnerNameNotifications.shared.follow($1) }
            }
    }

    private func showBanner(for notice: RootNotice?) {
        guard let notice else {
            return
        }

        bannerCenter.show(
            .error(
                title: String(localized: notice.title),
                message: String(localized: notice.message),
                timing: notice.bannerTiming
            ),
            for: notice.bannerSource
        )
        viewModel.dismissNotice()
    }

    private func showBanner(for notice: LocationMapViewModel.Notice?) {
        guard let notice else {
            return
        }

        bannerCenter.show(
            .error(
                title: String(localized: notice.title),
                message: String(localized: notice.message(partnerName: partnerNameForCopy)),
                // Location permission is fixed in Settings, after the banner would have gone.
                timing: notice == .permissionDenied ? .untilDismissed : .standard
            ),
            for: notice == .permissionDenied ? .locationPermission : nil
        )
        locationViewModel.dismissNotice()
    }

    var partnerNameForCopy: String {
        viewModel.currentPartnerDisplayName?.trimmedNonEmpty
            ?? String(localized: .pairingCelebrationPartnerName)
    }

    /// What the automatic location feeds depend on. See `LocationUpdateController`.
    struct LocationUpdateInputs: Equatable {
        let identity: LocationIdentity
        /// `nil` until the sharing choice has loaded.
        let sharingEnabled: Bool?
        /// Sharing is on but paused. The checks while open stop until the pause ends.
        let isSharingPaused: Bool
        let isAppActive: Bool
    }

    var locationUpdateInputs: LocationUpdateInputs {
        LocationUpdateInputs(
            identity: locationIdentity,
            sharingEnabled: mayPresentProtectedContent && locationViewModel.hasResolvedSharingPreference
                ? locationViewModel.sharingEnabled : nil,
            isSharingPaused: locationViewModel.isSharingPaused,
            isAppActive: mayPresentProtectedContent && scenePhase == .active
        )
    }

    func locationUpdateInputsChanged(to inputs: LocationUpdateInputs) {
        guard allowsSystemIntegrations else { return }
        let controller = LocationUpdateController.shared
        controller.onCheckWhileOpen = { [locationViewModel] in
            await locationViewModel.refreshOwnLocationIfSharingEnabled(
                source: .foregroundOpen,
                mayPromptForAuthorization: false
            )
        }
        controller.update(
            identity: inputs.identity,
            sharingEnabled: inputs.sharingEnabled,
            isSharingPaused: inputs.isSharingPaused,
            isAppActive: inputs.isAppActive
        )
    }

    /// What Home Screen quick actions depend on (`CallQuickActions`).
    struct CallQuickActionInputs: Equatable {
        let state: AppState
        let partnerName: String?
        let coupleID: UUID?
        let isAppLockEnabled: Bool
        let isPurging: Bool
    }

    var callQuickActionInputs: CallQuickActionInputs {
        CallQuickActionInputs(
            state: viewModel.state,
            partnerName: viewModel.currentPartnerUserID != nil ? partnerNameForCopy : nil,
            coupleID: viewModel.currentActiveCoupleID,
            isAppLockEnabled: AppLockModel.shared.isEnabled,
            isPurging: !mayPresentProtectedContent || viewModel.inFlightAccessPrivacyPurge != nil
        )
    }

    func callQuickActionInputsChanged(to inputs: CallQuickActionInputs) {
        guard allowsSystemIntegrations else { return }
        CallQuickActions.sync(
            state: inputs.state,
            partnerName: inputs.partnerName,
            coupleID: inputs.coupleID,
            isAppLockEnabled: inputs.isAppLockEnabled,
            isPurging: inputs.isPurging
        )
    }
}

struct PartnerAvatarIdentity: Equatable {
    let coupleID: UUID
    let assetID: UUID?
}
