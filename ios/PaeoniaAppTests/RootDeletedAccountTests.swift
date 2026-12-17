import Foundation
import Testing
@testable import PaeoniaApp

/// An account deleted somewhere else, such as on the person's other phone, leaves this
/// phone the way an in-app deletion does. A session that only ends loses its data too
/// (`RootSessionLifecycleTests`).
@MainActor
struct RootDeletedAccountTests {
    private let userID = UUID()

    private var completeSession: AuthSession {
        .test(id: userID.uuidString, profileStatus: .complete)
    }

    /// Deleting the account on the person's other phone ends this phone's session too.
    @Test func sessionThatEndsBecauseTheAccountWasDeletedRemovesItsData() async {
        let provider = ProviderSessionFlag()
        let syncService = TestPaeoniaSyncService()
        let ownerStore = InMemoryRootDeviceOwnerStore()
        let viewModel = RootViewModel(
            syncService: syncService,
            authService: FlowAuthService(restoredSession: completeSession, accountDeleted: true),
            accessRouteService: ScriptedAccessRouteService([.pairedForFlowTest(ownerUserID: userID)]),
            accessSnapshotStore: InMemoryAccessSyncSnapshotRepository(),
            systemSideEffects: NoOpRootSystemSideEffects(),
            deviceOwnerStore: ownerStore,
            authProviderSessionIsActive: { provider.isActive }
        )
        await viewModel.start()
        #expect(viewModel.state == .paired)

        provider.isActive = false

        #expect(await waitUntil { await syncService.resetCallCount == 1 })
        let purgedSession = await syncService.configuredSessions.last.flatMap { $0 }
        #expect(purgedSession?.userID == userID)
        #expect(ownerStore.ownerUserID == nil)
        #expect(viewModel.state == .unauthenticated)
    }

    @Test func launchThatFindsTheAccountDeletedRemovesItsData() async {
        let syncService = TestPaeoniaSyncService()
        let ownerStore = InMemoryRootDeviceOwnerStore(ownerUserID: userID.uuidString)
        let viewModel = RootViewModel(
            syncService: syncService,
            authService: FlowAuthService(
                restoreError: PaeoniaConvexError.server(code: "42501", message: "account deletion is in progress")
            ),
            accessRouteService: ScriptedAccessRouteService([.pairedForFlowTest(ownerUserID: userID)]),
            accessSnapshotStore: InMemoryAccessSyncSnapshotRepository(),
            systemSideEffects: NoOpRootSystemSideEffects(),
            deviceOwnerStore: ownerStore
        )

        await viewModel.start()

        #expect(await syncService.resetCallCount == 1)
        let purgedSession = await syncService.configuredSessions.last.flatMap { $0 }
        #expect(purgedSession?.userID == userID)
        #expect(ownerStore.ownerUserID == nil)
        #expect(viewModel.state == .unauthenticated)
    }
}
