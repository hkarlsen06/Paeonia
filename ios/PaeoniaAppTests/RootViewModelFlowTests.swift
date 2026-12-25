import AuthenticationServices
import Foundation
import Testing
@testable import PaeoniaApp

/// Root routing during sign-in, the first day, slow launches, profile saves,
/// route refreshes and account deletion.
@MainActor
struct RootViewModelFlowTests {
    private let userID = UUID()

    private var completeSession: AuthSession {
        .test(id: userID.uuidString, profileStatus: .complete)
    }

    private func makeViewModel(
        auth: any AuthServicing,
        access: any AccessRouteServicing,
        store: InMemoryAccessSyncSnapshotRepository = InMemoryAccessSyncSnapshotRepository(),
        syncService: TestPaeoniaSyncService = TestPaeoniaSyncService(),
        celebrationStore: TestPairingCelebrationStore = TestPairingCelebrationStore(),
        savedAccessGracePeriod: Duration = .seconds(1)
    ) -> RootViewModel {
        RootViewModel(
            syncService: syncService,
            authService: auth,
            accessRouteService: access,
            accessSnapshotStore: store,
            inviteStore: TestPairingInviteStore(),
            pairingCelebrationStore: celebrationStore,
            systemSideEffects: NoOpRootSystemSideEffects(),
            savedAccessGracePeriod: savedAccessGracePeriod
        )
    }

    // MARK: - Holding the current screen

    @Test func signInKeepsTheSignInScreenWhileAccessResolves() async {
        let access = ScriptedAccessRouteService([.unpairedForFlowTest], blockedCall: 1)
        let viewModel = makeViewModel(
            auth: FlowAuthService(signInSession: completeSession),
            access: access
        )
        await viewModel.start()
        #expect(viewModel.state == .unauthenticated)

        let signIn = Task { await viewModel.signInWithGoogle() }
        await access.waitForBlockedCall()

        #expect(viewModel.state == .unauthenticated)
        #expect(viewModel.signingInWith == .google)

        await access.release()
        await signIn.value
        #expect(viewModel.state == .unpaired)
        #expect(viewModel.signingInWith == nil)
        #expect(!viewModel.isWorking)
    }

    @Test func failedSignInClearsTheButtonSpinner() async {
        let viewModel = makeViewModel(
            auth: FlowAuthService(signInSession: nil),
            access: ScriptedAccessRouteService([.unpairedForFlowTest])
        )
        await viewModel.start()

        await viewModel.signInWithGoogle()

        #expect(viewModel.signingInWith == nil)
        #expect(viewModel.notice == .signInFailed(.other))
        #expect(viewModel.state == .unauthenticated)
    }
}

// MARK: - First day after pairing

extension RootViewModelFlowTests {
    @Test(arguments: [true, false])
    func continuingBeforeVerificationSurvivesRelaunchWithoutPublishingProgress(joined: Bool) async {
        let couple = UUID()
        let resolution = AccessRouteResolution.pairedForFlowTest(
            ownerUserID: userID, coupleID: couple, acceptedInvite: joined
        )
        let access = ScriptedAccessRouteService([resolution])
        let store = TestPairingCelebrationStore()
        let auth = ClerkAuthService(gateway: FakeAuthGateway(
            remoteSession: .test(provider: .apple),
            profile: .test(userID: userID.uuidString, onboardingCompletedAt: .now)
        ))
        let pending = makeViewModel(auth: auth, access: access, celebrationStore: store)
        pending.applyAccessResolution(resolution, for: completeSession)
        pending.consumePairingCelebration()
        await pending.refreshAfterPairingChange()
        #expect(pending.isPairingCelebrationPresented)
        #expect(!pending.pendingPairingCelebration)
        pending.dismissPairingCelebration()

        let restarted = makeViewModel(auth: auth, access: access, celebrationStore: store)
        restarted.applyAccessResolution(resolution, for: completeSession)
        await restarted.refreshAfterPairingChange()
        #expect(!restarted.isPairingCelebrationPresented)
        #expect(!restarted.hasStartedSync)
        #expect(await access.firstDayFinishedCoupleIDs.isEmpty)

        // Once the root can open the couple, resume the appropriate first day.
        let opened = makeViewModel(
            auth: FlowAuthService(restoredSession: completeSession), access: access, celebrationStore: store
        )
        await opened.start()
        #expect(!opened.isPairingCelebrationPresented)
        #expect(opened.isFirstDayPresented == joined)
        if !joined {
            #expect(await waitUntil { await access.firstDayFinishedCoupleIDs == [couple] })
        }
    }

    /// Signing out clears this phone's record of the first day, so signing back in
    /// starts with an empty celebration store. The server's record decides.
    @Test func returningMemberWhoFinishedTheFirstDayLandsOnHomeAfterSigningIn() async {
        let access = ScriptedAccessRouteService([
            .pairedForFlowTest(ownerUserID: userID, firstDayFinishedAt: Date(timeIntervalSince1970: 1_900_000_000)),
        ])
        let viewModel = makeViewModel(auth: FlowAuthService(signInSession: completeSession), access: access)
        await viewModel.start()

        await viewModel.signInWithGoogle()

        #expect(viewModel.state == .paired)
        #expect(!viewModel.isPairingCelebrationPresented)
        #expect(!viewModel.isFirstDayPresented)
    }

    @Test func partnerWhoJoinedSeesTheFirstDayAndClosingItsQuestionTellsTheServer() async {
        let coupleID = UUID()
        let access = ScriptedAccessRouteService([
            .pairedForFlowTest(ownerUserID: userID, coupleID: coupleID, acceptedInvite: true)
        ])
        let viewModel = makeViewModel(auth: FlowAuthService(signInSession: completeSession), access: access)
        await viewModel.start()

        await viewModel.signInWithGoogle()
        #expect(viewModel.isPairingCelebrationPresented)

        viewModel.dismissPairingCelebration()
        #expect(viewModel.isFirstDayPresented)
        #expect(await access.firstDayFinishedCoupleIDs.isEmpty)

        viewModel.endFirstDaySequence()
        #expect(!viewModel.isFirstDayPresented)
        #expect(await access.firstDayFinishedCoupleIDs.isEmpty)

        viewModel.firstDayQuestionClosed()
        #expect(await waitUntil { await access.firstDayFinishedCoupleIDs == [coupleID] })
    }

    /// The same two people ended a relationship and tapped Start fresh. This phone
    /// finished the old couple's first day, but the new couple gets its own
    /// celebration and first day, and finishing the old one says nothing about it.
    @Test func freshStartAfterAnEndedCoupleCelebratesTheNewCouple() async {
        let oldCoupleID = UUID()
        let newCoupleID = UUID()
        let celebrationStore = TestPairingCelebrationStore(seenCoupleIDs: [oldCoupleID])
        celebrationStore.savePostPairingProgress(PostPairingProgress(isFinished: true), forCoupleID: oldCoupleID)
        let access = ScriptedAccessRouteService([
            .pairedForFlowTest(ownerUserID: userID, coupleID: newCoupleID, acceptedInvite: true)
        ])
        let viewModel = makeViewModel(
            auth: FlowAuthService(signInSession: completeSession),
            access: access,
            celebrationStore: celebrationStore
        )
        await viewModel.start()

        await viewModel.signInWithGoogle()
        #expect(viewModel.isPairingCelebrationPresented)
        #expect(await access.firstDayFinishedCoupleIDs.isEmpty)

        viewModel.dismissPairingCelebration()
        #expect(viewModel.isFirstDayPresented)
        viewModel.endFirstDaySequence()
        viewModel.firstDayQuestionClosed()
        #expect(await waitUntil { await access.firstDayFinishedCoupleIDs == [newCoupleID] })
    }

    // MARK: - Slow cold launch

    @Test func slowColdLaunchShowsTheSavedPairedStateUntilTheServerAnswers() async throws {
        let store = InMemoryAccessSyncSnapshotRepository()
        try await store.save(.testPaired(ownerUserID: userID, partnerDisplayName: "Riley"))
        let access = ScriptedAccessRouteService([.pairedForFlowTest(ownerUserID: userID)], blockedCall: 1)
        let viewModel = makeViewModel(
            auth: FlowAuthService(restoredSession: completeSession),
            access: access,
            store: store,
            savedAccessGracePeriod: .milliseconds(20)
        )

        let start = Task { await viewModel.start() }
        await access.waitForBlockedCall()

        #expect(await waitUntil { @MainActor in viewModel.state == .paired })
        #expect(viewModel.currentPartnerDisplayName == "Riley")

        await access.release()
        await start.value
        #expect(viewModel.state == .paired)
    }

    @Test func slowColdLaunchKeepsWaitingWhenTheSavedStateIsNotPaired() async throws {
        let store = InMemoryAccessSyncSnapshotRepository()
        try await store.save(.testEnded(ownerUserID: userID))
        let access = ScriptedAccessRouteService([.unpairedForFlowTest], blockedCall: 1)
        let viewModel = makeViewModel(
            auth: FlowAuthService(restoredSession: completeSession),
            access: access,
            store: store,
            savedAccessGracePeriod: .milliseconds(20)
        )

        let start = Task { await viewModel.start() }
        await access.waitForBlockedCall()
        try await Task.sleep(for: .milliseconds(150))

        #expect(viewModel.state == .launching)

        await access.release()
        await start.value
        #expect(viewModel.state == .unpaired)
    }

    @Test func serverResultReplacesTheSavedPairedPreviewAndPurges() async throws {
        let store = InMemoryAccessSyncSnapshotRepository()
        try await store.save(.testPaired(ownerUserID: userID))
        let syncService = TestPaeoniaSyncService()
        let access = ScriptedAccessRouteService([.unpairedForFlowTest], blockedCall: 1)
        let viewModel = makeViewModel(
            auth: FlowAuthService(restoredSession: completeSession),
            access: access,
            store: store,
            syncService: syncService,
            savedAccessGracePeriod: .milliseconds(20)
        )

        let start = Task { await viewModel.start() }
        await access.waitForBlockedCall()
        #expect(await waitUntil { @MainActor in viewModel.state == .paired })

        await access.release()
        await start.value
        #expect(viewModel.state == .unpaired)
        #expect(await syncService.relationshipAccessPurgePermanence == [true])
    }

    // MARK: - Profile save

    @Test func profileSaveKeepsARouteChangeThatArrivedDuringTheSave() async throws {
        let store = InMemoryAccessSyncSnapshotRepository()
        let auth = FlowAuthService(restoredSession: completeSession, gatesProfileUpdate: true)
        let access = ScriptedAccessRouteService(
            [.pairedForFlowTest(ownerUserID: userID), .pairedForFlowTest(ownerUserID: userID)],
            blockedCall: 2
        )
        let viewModel = makeViewModel(auth: auth, access: access, store: store)
        await viewModel.start()
        #expect(viewModel.state == .paired)

        let save = Task {
            await viewModel.updateCurrentProfile(displayName: "Mina", profilePhotoUpdate: .unchanged)
        }
        await auth.waitForProfileUpdate()

        // The partner leaves while the save is still sending.
        try await store.save(.testEnded(ownerUserID: userID))
        #expect(await waitUntil { @MainActor in viewModel.state == .relationshipEndedNotice })

        await auth.releaseProfileUpdate()
        await access.waitForBlockedCall()

        // The finished save must not put the old paired route back on screen.
        #expect(viewModel.state == .relationshipEndedNotice)
        #expect(viewModel.currentSession?.displayName == "Mina")

        await access.release()
        #expect(await save.value)
    }

    // MARK: - Route refresh

    /// The partner left. The access feed's ended notice is still purging when the root asks the
    /// server for the route again, because the keys moved on, and that call fails offline.
    @Test(.timeLimit(.minutes(1)))
    func aFailedRouteRefreshKeepsTheEndedNoticeThatIsStillPurging() async throws {
        let store = InMemoryAccessSyncSnapshotRepository()
        let syncService = TestPaeoniaSyncService()
        let access = OfflineAfterFirstAccessRouteService(first: .pairedForFlowTest(ownerUserID: userID))
        let viewModel = makeViewModel(
            auth: FlowAuthService(restoredSession: completeSession),
            access: access,
            store: store,
            syncService: syncService
        )
        await viewModel.start()
        #expect(viewModel.state == .paired)

        await syncService.holdRelationshipPurge()
        try await store.save(.testEnded(ownerUserID: userID))
        await syncService.waitForHeldRelationshipPurge()

        let refresh = Task { await viewModel.refreshRouteFromServer() }
        // A refresh that took over would wait for the purge once its call failed.
        _ = await waitUntil(timeout: .milliseconds(300)) { await access.callCount > 1 }
        await syncService.releaseRelationshipPurge()
        await refresh.value

        #expect(await waitUntil { @MainActor in viewModel.state == .relationshipEndedNotice })
    }

    // MARK: - Account deletion

    @Test func cancellingTheAppleSheetKeepsTheAccount() async {
        let auth = FlowAuthService(restoredSession: appleSession)
        let viewModel = makeViewModel(auth: auth, access: ScriptedAccessRouteService([.unpairedForFlowTest]))
        await viewModel.start()

        await viewModel.deleteAccount(
            reauthenticatingWith: StubAppleSignInProvider(error: ASAuthorizationError(.canceled))
        )

        #expect(await auth.deletionCodes.isEmpty)
        #expect(viewModel.state == .unpaired)
        #expect(!viewModel.isWorking)
    }

    @Test func appleFailureOtherThanCancelStillDeletes() async {
        let auth = FlowAuthService(restoredSession: appleSession)
        let viewModel = makeViewModel(auth: auth, access: ScriptedAccessRouteService([.unpairedForFlowTest]))
        await viewModel.start()

        await viewModel.deleteAccount(
            reauthenticatingWith: StubAppleSignInProvider(error: ASAuthorizationError(.failed))
        )

        #expect(await auth.deletionCodes == [nil])
        #expect(viewModel.state == .unauthenticated)
    }

    @Test func appleReauthenticationPassesTheFreshCode() async {
        let auth = FlowAuthService(restoredSession: appleSession)
        let viewModel = makeViewModel(auth: auth, access: ScriptedAccessRouteService([.unpairedForFlowTest]))
        await viewModel.start()

        await viewModel.deleteAccount(reauthenticatingWith: StubAppleSignInProvider(code: "fresh-code"))

        #expect(await auth.deletionCodes == ["fresh-code"])
    }

    @Test func secondDeleteWhileTheAppleSheetIsOpenIsIgnored() async {
        let auth = FlowAuthService(restoredSession: appleSession)
        let viewModel = makeViewModel(auth: auth, access: ScriptedAccessRouteService([.unpairedForFlowTest]))
        await viewModel.start()
        let provider = GatedAppleSignInProvider()

        let first = Task { await viewModel.deleteAccount(reauthenticatingWith: provider) }
        await provider.waitForSheet()
        await viewModel.deleteAccount(reauthenticatingWith: provider)
        provider.finish(code: "code")
        await first.value

        #expect(provider.signInCount == 1)
        #expect(await auth.deletionCodes == ["code"])
    }

    private var appleSession: AuthSession {
        AuthSession(
            id: userID.uuidString,
            provider: .apple,
            displayName: "Mina",
            timeZoneID: "Europe/Oslo",
            profilePhotoAssetID: nil,
            profileStatus: .complete
        )
    }
}
