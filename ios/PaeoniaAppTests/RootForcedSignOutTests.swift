import Foundation
import Testing
@testable import PaeoniaApp

/// A phone that another device signs out, as "Lost a device?" does to the person's
/// other devices, must never send work it queued before. Not even when the same
/// person signs in on it again.
@MainActor
struct RootForcedSignOutTests {
    private let userID = UUID()

    /// Written in Airplane Mode, signed out from another device, back online, and
    /// signed in again with the same account.
    @Test func aMessageQueuedBeforeAnotherDeviceSignedThisOneOutIsNeverSent() async throws {
        let phone = try PhoneWithOutbox()
        defer { phone.cleanUp() }
        let provider = ProviderSessionFlag()
        let session = AuthSession.test(id: userID.uuidString, profileStatus: .complete)
        let viewModel = RootViewModel(
            syncService: phone.sync,
            authService: FlowAuthService(restoredSession: session, signInSession: session),
            accessRouteService: ScriptedAccessRouteService([.pairedForFlowTest(ownerUserID: userID)]),
            accessSnapshotStore: InMemoryAccessSyncSnapshotRepository(),
            systemSideEffects: NoOpRootSystemSideEffects(),
            authProviderSessionIsActive: { provider.isActive }
        )
        await viewModel.start()
        #expect(viewModel.state == .paired)

        try await phone.queueMessage(ownerUserID: userID)
        await viewModel.syncAfterLocalChange()
        #expect(try await phone.waitingMessages(ownerUserID: userID) == 1)

        provider.isActive = false
        #expect(await waitUntil { @MainActor in viewModel.state == .unauthenticated && !viewModel.isWorking })
        #expect(viewModel.notice == .sessionEnded)
        await phone.handler.goOnline()

        provider.isActive = true
        await viewModel.signInWithGoogle()
        #expect(viewModel.state == .paired)
        await viewModel.refreshFromHomePull()

        #expect(await phone.handler.sentOperationIDs.isEmpty)
        #expect(try await phone.waitingMessages(ownerUserID: userID) == 0)
    }

    /// The session ended while the app was closed, as when another device signed this one out.
    @Test func launchThatFindsTheSessionEndedRemovesItsData() async {
        let syncService = TestPaeoniaSyncService()
        let ownerStore = InMemoryRootDeviceOwnerStore(ownerUserID: userID.uuidString)
        let viewModel = signedOutLaunch(syncService: syncService, ownerStore: ownerStore) { false }

        await viewModel.start()

        #expect(viewModel.state == .unauthenticated)
        #expect(await syncService.resetCallCount == 1)
        let purgedSession = await syncService.configuredSessions.last.flatMap { $0 }
        #expect(purgedSession?.userID == userID)
        #expect(ownerStore.ownerUserID == nil)
    }

    /// Before the provider has read its saved sign-in, a launch without a session proves
    /// nothing. Its answer decides.
    @Test func launchWaitsForTheProviderBeforeRemovingData() async {
        let provider = ProviderSessionFlag(isActive: nil)
        let syncService = TestPaeoniaSyncService()
        let ownerStore = InMemoryRootDeviceOwnerStore(ownerUserID: userID.uuidString)
        let viewModel = signedOutLaunch(syncService: syncService, ownerStore: ownerStore) { provider.isActive }

        await viewModel.start()
        #expect(await syncService.resetCallCount == 0)
        #expect(ownerStore.ownerUserID == userID.uuidString)

        provider.isActive = false

        #expect(await waitUntil { await syncService.resetCallCount == 1 })
        #expect(await waitUntil { @MainActor in ownerStore.ownerUserID == nil })
    }

    private func signedOutLaunch(
        syncService: TestPaeoniaSyncService,
        ownerStore: InMemoryRootDeviceOwnerStore,
        providerIsActive: @escaping @MainActor () -> Bool?
    ) -> RootViewModel {
        RootViewModel(
            syncService: syncService,
            authService: FlowAuthService(),
            accessRouteService: ScriptedAccessRouteService([.pairedForFlowTest(ownerUserID: userID)]),
            accessSnapshotStore: InMemoryAccessSyncSnapshotRepository(),
            systemSideEffects: NoOpRootSystemSideEffects(),
            deviceOwnerStore: ownerStore,
            authProviderSessionIsActive: providerIsActive
        )
    }
}

/// The real sync service, outbox and privacy purge on an in-memory store. Only the
/// network is fake.
@MainActor
private struct PhoneWithOutbox {
    let handler: OfflineMessageHandler
    let sync: PaeoniaSyncService
    private let outbox: SwiftDataPendingSyncOperationRepository
    private let suite = "RootForcedSignOutTests.\(UUID().uuidString)"

    init() throws {
        let local = try PaeoniaLocalStore(inMemory: true)
        let defaults = try #require(UserDefaults(suiteName: suite))
        handler = OfflineMessageHandler(operationKind: .sendThreadMessage)
        outbox = SwiftDataPendingSyncOperationRepository(container: local.container)
        sync = PaeoniaSyncService(
            streams: [PendingSyncOperationDrainStream(handlers: [handler])],
            stateStore: InMemorySyncStateRepository(),
            pendingOperationStore: outbox,
            localPrivacyPurger: LocalPrivacyPurgeService(
                recordStore: SwiftDataLocalPrivacyRecordStore(container: local.container),
                privateContentPurger: NoPrivateContent(),
                entityIndex: FakeSpotlightIndex(),
                retryStore: UserDefaultsLocalPrivacyPurgeRetryStore(defaults: defaults),
                automaticallyRetry: false
            ),
            networkPaths: { AsyncStream { $0.finish() } }
        )
    }

    func queueMessage(ownerUserID: UUID) async throws {
        let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        try await outbox.enqueue(PendingSyncOperationRequest(
            ownerUserID: ownerUserID,
            operation: operation,
            operationKind: .sendThreadMessage,
            idempotencyScope: "chat:\(operation.id)"
        ))
    }

    func waitingMessages(ownerUserID: UUID) async throws -> Int {
        try await outbox.inFlightOperations(ownerUserID: ownerUserID, kind: .sendThreadMessage).count
    }

    func cleanUp() {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }
}

/// Fails every send like Airplane Mode until `goOnline`, then records what it sends.
private actor OfflineMessageHandler: PendingSyncOperationHandling {
    nonisolated let operationKind: SyncPendingOperationKind
    private var isOnline = false
    private(set) var sentOperationIDs: [UUID] = []

    init(operationKind: SyncPendingOperationKind) {
        self.operationKind = operationKind
    }

    func goOnline() {
        isOnline = true
    }

    func send(
        _ operation: PendingSyncOperationSnapshot,
        context _: SyncContext
    ) throws -> PendingSyncOperationSendResult {
        guard isOnline else { throw URLError(.notConnectedToInternet) }
        sentOperationIDs.append(operation.operation.id)
        return .succeeded
    }
}

private struct NoPrivateContent: LocalPrivateContentPurging {
    func purge(ownerUserID _: UUID, scope _: LocalPrivacyPurgeScope) {}
    func removePrivateFiles(_: LocalPrivateFileGroup, ownerUserID _: UUID, scope _: LocalPrivacyPurgeScope) {}
}
