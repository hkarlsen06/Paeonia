import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct LockedLocationLaunchTests {
    @Test func lockedStartupAndRelockNeverStartRegularSyncOrFeatureFeeds() async {
        let owner = UUID()
        let session = AuthSession.test(id: owner.uuidString, profileStatus: .complete)
        let remote = RemoteAuthSession.test(provider: .apple)
        let gateway = FakeAuthGateway(
            remoteSession: remote,
            profile: .test(userID: owner.uuidString, onboardingCompletedAt: Date()),
            launchAccess: .pairedForFlowTest(ownerUserID: owner)
        )
        let cache = FakeAuthSessionCache(session: session, accountID: remote.accountID)
        let sync = TestPaeoniaSyncService()
        let feeds = LockedFeedProbe()
        let model = RootViewModel(
            syncService: sync,
            authService: ClerkAuthService(gateway: gateway, sessionCache: cache),
            accessRouteService: ScriptedAccessRouteService([.pairedForFlowTest(ownerUserID: owner)]),
            accessSnapshotStore: InMemoryAccessSyncSnapshotRepository(),
            inviteStore: TestPairingInviteStore(),
            pairingCelebrationStore: TestPairingCelebrationStore(),
            systemSideEffects: NoOpRootSystemSideEffects(),
            liveSync: feeds,
            deviceOwnerStore: InMemoryRootDeviceOwnerStore(ownerUserID: owner.uuidString),
            authProviderSessionIsActive: { true }
        )

        await model.start(deferringSyncUntilLaunchCompletes: true)
        #expect(model.state == .paired)
        await model.finishDeferredLaunchStartup()
        #expect(!model.hasStartedSync)
        // A session that had already started before a re-lock must also
        // stay out of the ordinary runOnce and paired-presentation paths.
        model.hasStartedSync = true
        await model.syncAfterLocalLocationChange()
        await model.synchronizePairedPresentationData()
        #expect(await sync.configuredSessions.isEmpty)
        #expect(await sync.startCallCount == 0)
        #expect(await sync.runOnceReasons.isEmpty)
        #expect(await feeds.started.isEmpty)
    }
}

private actor LockedFeedProbe: LiveSyncCoordinating {
    private(set) var started: [SyncSession] = []
    func start(session: SyncSession) { started.append(session) }
    func stop() {}
    func pause() {}
    func resume() {}
}
