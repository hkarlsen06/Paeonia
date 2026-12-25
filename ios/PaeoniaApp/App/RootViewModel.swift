import Foundation
import Observation
#if DEBUG
import OSLog
#endif

/// Root auth, access, and pairing state. Sign-in, sign-out, profile, and
/// deletion live in `RootViewModel+Account.swift`; access resolution and
/// privacy purges in `RootViewModel+AccessResolution.swift`; sync startup and
/// live access observation in `RootViewModel+Sync.swift`.
@Observable
final class RootViewModel {
    #if DEBUG
    let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "no.paeonia.app",
        category: "Auth"
    )
    #endif

    let syncService: any PaeoniaSyncing
    /// Live subscriptions follow the same session as `syncService`. Nil in tests
    /// and developer scenarios that inject their own sync service.
    let liveSync: (any LiveSyncCoordinating)?
    let privacyLifecycle: RootPrivacyLifecycle
    let authService: any AuthServicing
    let accessRouteService: (any AccessRouteServicing)?
    let accessSnapshotStore: (any AccessSyncSnapshotPersisting)?
    let inviteStore: any PairingInviteStoring
    let systemSideEffects: any RootSystemSideEffecting
    let deviceOwnerStore: any RootDeviceOwnerStoring
    /// The profile photos saved on this phone, read without the network. The launch
    /// decodes both avatars' photos from it so Home's first frame shows them.
    let savedProfilePhotos: (any ProfilePhotoImageProviding)?
    /// The signed-out flow from welcome to sign-in.
    let welcomeFlow: WelcomeFlowModel
    /// Whether the auth provider still has an active session right now, read
    /// without a network call. `nil` from the closure means it is still
    /// loading. Without a closure (tests, development sign-in) nothing is watched.
    let authProviderSessionIsActive: (@MainActor () -> Bool?)?
    /// Whether Apple is linked to the account, also when the person signed in
    /// with Google. Account deletion asks Apple for a fresh authorization code
    /// then, which the server needs to revoke Sign in with Apple. Without a
    /// closure only a session that signed in with Apple counts.
    let appleIsLinked: (@MainActor () async -> Bool)?
    /// Whether the saved sign-in can be read right now. It cannot when iOS
    /// launches the app in the background before the first unlock after a restart.
    let storedSessionIsReadable: @MainActor () -> Bool
    @ObservationIgnored private var authProviderWatch: Task<Void, Never>?
    /// How long a cold launch waits for the server before it shows the access
    /// state saved on this phone. The server result still replaces it later.
    let savedAccessGracePeriod: Duration

    /// Written only by this type and its extensions.
    var route: RootRoute = .launching {
        didSet {
            // A new pairing, account, or relationship always starts on Home.
            if route.appState != .paired {
                selectedMainTab = .us
            }
        }
    }
    /// Set only by this type and its extensions.
    var isWorking = false
    /// The provider of the sign-in that is running, so only its button shows a
    /// spinner. Cleared when that sign-in finishes, whatever the outcome.
    var signingInWith: AuthProvider?
    var notice: RootNotice?
    /// Set when Paeonia data deletion succeeded but Apple could not revoke the
    /// Sign in with Apple authorization automatically.
    var requiresManualAppleRevocation = false
    private(set) var isShowingWidgetDrawing = false
    /// The "Download my data" screen, opened by the notification that says the download is ready.
    var isShowingDataExport = false
    /// The selected paired tab. Owned here (rather than in the tab view) so that
    /// navigation intent can move the user to the right tab and present its
    /// destination as one atomic change. See [openWidgetDrawing].
    private(set) var selectedMainTab: MainTab = .us
    private var celebration: RootPairingCelebrationState
    /// Where the celebration and the first day sequence keep their progress.
    let pairingCelebrationStore: any PairingCelebrationStoring
    /// Changes whenever a signed-in session ends on this phone. Async work that
    /// started under an older session compares it after each suspension and
    /// stops instead of acting for someone who already left.
    @ObservationIgnored var sessionEpoch = 0
    @ObservationIgnored var isSavingProfile = false
    @ObservationIgnored var hasStartedSync = false
    @ObservationIgnored var configuredSyncSession: SyncSession?
    @ObservationIgnored var accessResolutionGeneration = 0
    @ObservationIgnored var inFlightAccessPrivacyPurge: (
        id: UUID,
        task: Task<LocalPrivacyPurgeResult, Never>
    )?
    /// Re-routes when the live access feed writes a new snapshot. One task per
    /// signed-in user, started with sync and stopped on sign-out.
    @ObservationIgnored var accessObservation: (userID: UUID, task: Task<Void, Never>)?
    /// A launch found nobody signed in before the auth provider had read its
    /// saved sign-in, so it could not tell whether the last session on this
    /// phone ended. See `removeDataOfEndedSession`.
    @ObservationIgnored var endedSessionAwaitsProvider = false
    @ObservationIgnored private var opensWidgetDrawingWhenPaired = false
    /// The session restore that `beginLaunch()` started. `refreshAuthRoute()`
    /// takes it, so a launch awaits the call that is already running.
    @ObservationIgnored var launchRestore: Task<Result<RestoredSession?, any Error>, Never>?
    /// The saved state `beginLaunch()` read for the first frame of Home.
    @ObservationIgnored var savedLaunchState: Task<SavedLaunchState?, Never>?

    /// True while the one-time celebration interstitial is presented above the
    /// paired state. The regular paired screen is shown once this is false.
    var isPairingCelebrationPresented: Bool {
        celebration.isPresented
    }

    /// True when the currently presented celebration should play its intro. This
    /// is cleared once the celebration has claimed it, while the interstitial
    /// itself stays visible until the user dismisses it.
    var pendingPairingCelebration: Bool {
        celebration.playsIntro
    }

    /// True while the first day sequence after the celebration covers the paired
    /// screen.
    var isFirstDayPresented: Bool {
        celebration.isFirstDayPresented
    }

    /// The presented celebration is for a couple that came back through a restore.
    var isReunionCelebration: Bool {
        celebration.isReunion
    }

    init(
        syncService: (any PaeoniaSyncing)? = nil,
        authService: (any AuthServicing)? = nil,
        accessRouteService: (any AccessRouteServicing)? = nil,
        accessSnapshotStore: (any AccessSyncSnapshotPersisting)? = nil,
        inviteStore: (any PairingInviteStoring)? = nil,
        pairingCelebrationStore: (any PairingCelebrationStoring)? = nil,
        systemSideEffects: (any RootSystemSideEffecting)? = nil,
        liveSync: (any LiveSyncCoordinating)? = nil,
        deviceOwnerStore: (any RootDeviceOwnerStoring)? = nil,
        savedProfilePhotos: (any ProfilePhotoImageProviding)? = nil,
        welcomeFlow: WelcomeFlowModel? = nil,
        authProviderSessionIsActive: (@MainActor () -> Bool?)? = nil,
        appleIsLinked: (@MainActor () async -> Bool)? = nil,
        storedSessionIsReadable: @escaping @MainActor () -> Bool = { true },
        savedAccessGracePeriod: Duration = .seconds(1)
    ) {
        self.authProviderSessionIsActive = authProviderSessionIsActive
        self.appleIsLinked = appleIsLinked
        self.storedSessionIsReadable = storedSessionIsReadable
        let resolvedLiveSync = liveSync ?? (syncService == nil ? LiveSyncCoordinator.makeDefault() : nil)
        let resolvedSyncService = syncService ?? PaeoniaSyncService(liveSync: resolvedLiveSync)
        self.syncService = resolvedSyncService
        self.liveSync = resolvedLiveSync
        self.privacyLifecycle = RootPrivacyLifecycle(syncService: resolvedSyncService)
        self.authService = authService ?? AuthServiceFactory.makeDefault()
        self.accessRouteService = accessRouteService ?? (try? RemoteAccessRouteService.live())
        self.accessSnapshotStore = accessSnapshotStore
            ?? SwiftDataAccessSyncSnapshotRepository(container: PaeoniaLocalStore.shared.container)
        self.inviteStore = inviteStore ?? UserDefaultsPairingInviteStore.shared
        let resolvedCelebrationStore = pairingCelebrationStore ?? UserDefaultsPairingCelebrationStore.shared
        self.pairingCelebrationStore = resolvedCelebrationStore
        self.celebration = RootPairingCelebrationState(store: resolvedCelebrationStore)
        self.systemSideEffects = systemSideEffects ?? LiveRootSystemSideEffects()
        // Tests and developer scenarios inject a sync service and get a private
        // in-memory owner, so they never read or clear the real phone's marker.
        let resolvedOwnerStore = deviceOwnerStore
            ?? (syncService == nil ? UserDefaultsRootDeviceOwnerStore() : InMemoryRootDeviceOwnerStore())
        self.deviceOwnerStore = resolvedOwnerStore
        // Tests and scenarios never read the real phone's photos.
        self.savedProfilePhotos = savedProfilePhotos ?? (syncService == nil ? FileProfilePhotoImageCache.live() : nil)
        // The same split for the signed-out flow: tests and scenarios keep its notes in memory.
        self.welcomeFlow = welcomeFlow ?? (syncService == nil
            ? WelcomeFlowModel()
            : WelcomeFlowModel(
                store: InMemoryWelcomeFlowStore(),
                startDateQueue: FirstDayStartedOnQueue(pendingOperationStore: InMemoryPendingSyncOperationRepository())
            ))
        self.savedAccessGracePeriod = savedAccessGracePeriod
    }

    func start(deferringSyncUntilLaunchCompletes: Bool = false) async {
        watchAuthProviderSession()
        let hasPurged = await privacyLifecycle.retryPending()
        await settleHeldCouple()
        if hasPurged {
            // A purge that is still pending could leave data of an ended
            // relationship behind, so the saved state is not shown until it is done.
            await showSavedLaunchPreview()
        }
        await refreshAuthRoute()
        if !deferringSyncUntilLaunchCompletes {
            await startSyncIfNeeded()
        }
    }

    /// Starts background sync after the cold-launch animation and first content
    /// entrance have finished. Auth/access resolution still happens before the
    /// reveal; only work that is not needed to choose the first screen is deferred.
    func finishDeferredLaunchStartup() async {
        await startSyncIfNeeded()
    }

    /// Follows the auth provider's session for the life of the app. When it
    /// ends on its own (expired, refused, or ended on another device), the
    /// person goes back to sign-in instead of seeing every save fail, and the
    /// phone loses their data as on sign-out (`authSessionEnded`).
    private func watchAuthProviderSession() {
        guard authProviderWatch == nil, let isActive = authProviderSessionIsActive else {
            return
        }

        let sessionStates = Observations { isActive() }
        authProviderWatch = Task { [weak self] in
            for await state in sessionStates where state == false {
                await self?.authSessionEnded()
            }
        }
    }

    /// Clears the current notice after it has been handed to the app banner.
    func dismissNotice() {
        notice = nil
    }

    /// Lets the tab bar write the user's manual tab selection back into the
    /// single source of truth.
    func selectMainTab(_ tab: MainTab) {
        selectedMainTab = tab
    }

    /// Opens the couple's widget drawing screen. The screen is a destination on
    /// the Us tab, so opening it always selects Home first; presenting it on a
    /// non-visible tab would otherwise leave it hidden behind whatever tab the
    /// user was last on.
    func openWidgetDrawing() {
        switch state {
        case .paired:
            presentWidgetDrawing()
        case .launching:
            opensWidgetDrawingWhenPaired = true
        default:
            opensWidgetDrawingWhenPaired = false
        }
    }

    func dismissPresentedDestination() {
        isShowingWidgetDrawing = false
    }

    /// Selects the Us tab and presents the widget drawing destination as one
    /// atomic change. The single entry point keeps the "drawing lives on Home"
    /// rule in one place for every caller (direct tap and deferred deep link).
    private func presentWidgetDrawing() {
        selectedMainTab = .us
        isShowingWidgetDrawing = true
    }

    /// Marks the pairing celebration intro as claimed so a SwiftUI view recreation
    /// cannot replay it while the interstitial is still on screen.
    func consumePairingCelebration() {
        celebration.consumeIntro()
    }

    func refreshAfterInviteAccepted() async {
        guard let session = currentSession else {
            await refreshAuthRoute()
            await startSyncIfNeeded()
            return
        }

        let purgeFinished = await privacyLifecycle.retryPending()
        guard let currentSession, AuthUserIdentity.matches(currentSession.id, session.id) else { return }
        guard purgeFinished else {
            // A permanent owner-scoped purge from an earlier relationship must
            // finish before the new couple can write local content that the
            // delayed retry would otherwise remove.
            await resolveAccessRoute(for: session)
            await startSyncIfNeeded()
            schedulePrivacyPurgeRecovery(for: session)
            return
        }

        // A join response alone cannot start the celebration. Wait for access
        // to confirm the new couple even if the device check arrives first.
        await resolveAccessRoute(for: session)
        await startSyncIfNeeded()
    }

    /// `launchAccess` is the access state the restore already fetched. It saves
    /// the second server call that resolving access would make.
    func apply(_ authRoute: AuthRoute, launchAccess: RemoteAccessSnapshot? = nil) async {
        switch authRoute {
        case .signedOut:
            if currentSession != nil {
                await endSessionEndedElsewhere()
                return
            }
            showSignedOut()
        case let .onboarding(session):
            await clearDataFromAnotherAccount(before: session)
            await welcomeFlow.sessionStarted(ownerUserID: session.id)
            stopObservingAccessChanges()
            invalidateAccessResolution()
            leaveRelationshipSurfaces()
            route = .onboarding(session)
        case let .limitedAuthenticated(session):
            await clearDataFromAnotherAccount(before: session)
            await welcomeFlow.sessionStarted(ownerUserID: session.id)
            await resolveAccessRoute(for: session, launchAccess: launchAccess)
        }
    }

    /// Commits a resolved access route and, in the same step, decides whether the
    /// one-time pairing celebration should be presented above the paired screen.
    func applyAccessResolution(_ resolution: AccessRouteResolution, for session: AuthSession) {
        celebration.update(for: resolution)
        welcomeFlow.accessChanged(to: resolution.route, ownerUserID: session.id)
        if resolution.route != .paired {
            clearPendingWidgetDrawingOpen()
        }
        route = .access(session, resolution)
        presentPendingWidgetDrawingIfNeeded(for: resolution.route)
        recordFinishedFirstDayIfNeeded()
        recordSeenReunionIfNeeded()
    }

    /// Clears everything that belongs to the paired surface: the celebration,
    /// an open drawing screen, a drawing deep link waiting for launch, and the
    /// app icon number.
    func leaveRelationshipSurfaces() {
        celebration.clear()
        clearPendingWidgetDrawingOpen()
        systemSideEffects.clearAppBadge()
    }

    private func presentPendingWidgetDrawingIfNeeded(for accessRoute: AccessRoute) {
        guard opensWidgetDrawingWhenPaired else {
            return
        }

        opensWidgetDrawingWhenPaired = false
        if accessRoute == .paired {
            presentWidgetDrawing()
        }
    }

    private func clearPendingWidgetDrawingOpen() {
        opensWidgetDrawingWhenPaired = false
        dismissPresentedDestination()
    }
}

// MARK: - First day

extension RootViewModel {
    /// Dismissing the celebration leads to the first day sequence, which only someone
    /// who joined with the partner's code has.
    var celebrationLeadsToFirstDay: Bool {
        celebration.leadsToFirstDay(route.accessResolution)
    }

    /// The person who started the couple lands on Home, and their first day is
    /// recorded as finished at once.
    func dismissPairingCelebration() {
        // The couple's first flower opens once this person has read an answer, so none that they read
        // in an earlier couple may be left.
        if isPairingCelebrationPresented, !isReunionCelebration,
           let ownerUserID = currentSession.flatMap({ UUID(uuidString: $0.id) }) {
            systemSideEffects.forgetSeenPartnerAnswers(ownerUserID: ownerUserID)
        }
        celebration.dismiss(currentResolution: route.accessResolution)
        recordFinishedFirstDayIfNeeded()
        recordSeenReunionIfNeeded()
    }

    /// The sequence's steps are over and today's question opens next. The first day
    /// is recorded as finished only once that question closes, so an app kill while
    /// it is open brings it back.
    func endFirstDaySequence() {
        celebration.endFirstDaySequence()
    }

    /// Today's question, opened at the end of the first day sequence, closed.
    func firstDayQuestionClosed() {
        celebration.finishFirstDay(currentResolution: route.accessResolution)
        recordFinishedFirstDayIfNeeded()
    }

    /// Tells the server this person finished the first day sequence, so signing
    /// out or another phone never plays it again. A failed call is sent again
    /// with the next access check.
    private func recordFinishedFirstDayIfNeeded() {
        guard canRunOrdinarySync, let resolution = route.accessResolution,
              celebration.needsFirstDayRecorded(for: resolution),
              let coupleID = resolution.activeCoupleID,
              let accessRouteService
        else {
            return
        }
        Task {
            try? await accessRouteService.markFirstDayFinished(coupleID: coupleID)
        }
    }

    /// Tells the server this person saw the reunion celebration, so signing out
    /// or another phone never plays it again. A failed call is sent again with
    /// the next access check.
    private func recordSeenReunionIfNeeded() {
        guard let resolution = route.accessResolution,
              let reunion = celebration.reunionToRecord(for: resolution),
              let accessRouteService
        else {
            return
        }
        Task {
            try? await accessRouteService.markReunionCelebrationSeen(coupleID: reunion.coupleID)
        }
    }
}
