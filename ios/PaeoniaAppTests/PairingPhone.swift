// Only a simulator's throwaway test host may hold the shared caches that a purge clears.
#if os(iOS) && targetEnvironment(simulator)
import Foundation
import SwiftUI
import Testing
@testable import PaeoniaApp

/// One phone across launches: the saved access state, queue, drafts and letter are the real ones, and
/// only the server's answers and the live socket are the test's.
@MainActor
final class PairingPhone {
    struct Words {
        let message: UUID
        let photo: UUID
    }

    let owner = UUID()
    let couple = UUID()
    let server = AccessServer()
    let saved: SwiftDataAccessSyncSnapshotRepository
    let queue: SwiftDataPendingSyncOperationRepository
    let letters: WaitingLetterStore
    private let root = URL.temporaryDirectory.appending(path: "RootAccessFallback-\(UUID().uuidString)")
    private let widgets = WidgetCanvasTestEnvironment()
    private let fixture: LivePurgeFixture
    private let photos: FileDailyAnswerMediaDraftStore
    private var socket = RecordingLiveTransport()
    private let defaultsName = "RootAccessFallbackTests.\(UUID().uuidString)"
    private let defaults: UserDefaults

    init() throws {
        defaults = try #require(UserDefaults(suiteName: defaultsName))
        letters = WaitingLetterStore(directoryURL: root.appending(path: "letters"))
        photos = FileDailyAnswerMediaDraftStore(directoryURL: root.appending(path: "daily"))
        fixture = try LivePurgeFixture(
            widgetCanvas: widgets.makeService(), memoryMediaURL: root.appending(path: "memory"),
            dailyDrafts: photos, waitingLetters: letters
        )
        let container = fixture.localStore.container
        saved = SwiftDataAccessSyncSnapshotRepository(container: container, profilePhotoCache: nil)
        queue = SwiftDataPendingSyncOperationRepository(container: container)
    }

    /// Read from disk each time, as after a launch.
    var owners: UserDefaultsRootDeviceOwnerStore { UserDefaultsRootDeviceOwnerStore(defaults: defaults) }

    func cleanUp() {
        defaults.removePersistentDomain(forName: defaultsName)
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: widgets.containerURL.deletingLastPathComponent())
    }

    func launch() -> RootViewModel {
        socket = RecordingLiveTransport()
        let feeds = LiveSyncCoordinator(
            feeds: [AccessLiveFeed(snapshotStore: saved)], live: LiveQueryService(transport: socket)
        )
        let session = AuthSession.test(id: owner.uuidString, profileStatus: .complete)
        return RootViewModel(
            syncService: PaeoniaSyncService(
                streams: [RecordingSyncStream(streamKey: .relationship)], stateStore: InMemorySyncStateRepository(),
                pendingOperationStore: queue, localPrivacyPurger: fixture.purger, liveSync: feeds
            ),
            authService: FlowAuthService(restoredSession: session),
            accessRouteService: RemoteAccessRouteService(gateway: server), accessSnapshotStore: saved,
            inviteStore: TestPairingInviteStore(), pairingCelebrationStore: TestPairingCelebrationStore(),
            systemSideEffects: NoOpRootSystemSideEffects(), liveSync: feeds, deviceOwnerStore: owners
        )
    }

    func close(_ model: RootViewModel) async {
        model.stopObservingAccessChanges()
        await model.liveSync?.stop()
        await model.syncService.stop()
    }

    /// A running app whose feed saved `before`, and which then heard from the server that the
    /// partner joined. The feed has nothing to say about that yet.
    func joined(after before: RootAccessFallbackTests.Before) async throws -> RootViewModel {
        let earlier = switch before {
        case .neverPaired: access(nil)
        case .endedWithSomeoneElse: access(state(UUID(), .ended, .endedNoticeSeen, endedAt: 1_790_000_000))
        case .endedWithTheSamePartner: access(state(couple, .ended, .endedNoticeSeen, endedAt: 1_790_000_000))
        }
        // The server's first answer says they haven't paid, so the test sees when the feed's comes in.
        await server.answer(RemoteAccessSnapshot(
            userEntitlement: nil, coupleEntitlement: nil, relationshipState: earlier.relationshipState
        ))
        let model = launch()
        await model.start()
        try #require(model.state != .unpaired)
        try await feedSaves(earlier)
        try #require(await waitUntil { @MainActor in model.state == .unpaired })

        await server.answer(paired)
        await model.refreshAfterPairingChange()
        try #require(model.state == .paired)
        return model
    }

    /// Pushes `access` through the feed until the phone has saved it.
    func feedSaves(_ access: RemoteAccessSnapshot) async throws {
        try #require(await waitUntil {
            try? self.socket.send([access])
            let stored = try? await self.saved.load(ownerUserID: self.owner)
            return stored != nil && stored?.relationshipState == access.relationshipState
                && stored?.isBanned == access.isBanned
        })
    }

    /// Puts `access` in the phone's store while the app is closed.
    func save(_ access: RemoteAccessSnapshot) async throws {
        try await saved.save(AccessSyncSnapshot(
            ownerUserID: owner, userEntitlement: access.userEntitlement, coupleEntitlement: access.coupleEntitlement,
            relationshipState: access.relationshipState, isBanned: access.isBanned
        ))
    }

    /// Things for the partner that exist only here: a queued message, a photo answer that isn't
    /// sent, and the letter that waited for them.
    func writeSomething() async throws -> Words {
        let words = Words(message: UUID(), photo: UUID())
        try await queue.enqueue(PendingSyncOperationRequest(
            ownerUserID: owner, operation: SyncClientOperation(clientID: words.message, clientSequence: 1),
            operationKind: .sendThreadMessage, idempotencyScope: "thread", requestData: Data("Hello you".utf8),
            coupleID: couple
        ))
        try photos.writeStagedMedia(Data([1, 2, 3]), instanceID: words.photo)
        var letter = WaitingLetter(startedAt: .now)
        letter.unfinished.text = "the lighthouse"
        letter = letter.offered(to: couple, on: .now)
        try letters.update(ownerUserID: owner) { $0 = letter }
        return words
    }

    func has(_ words: Words) async throws -> Bool {
        let queued = try await isQueued(words)
        let letter = try letters.letter(ownerUserID: owner)
        return queued && photos.stagedMediaData(instanceID: words.photo) != nil && letter != nil
    }

    /// Settles the letter with what the root shows, as the app does on every change.
    func followLetter(in model: RootViewModel) {
        WaitingLetterModel(store: letters).follow(model.waitingLetterCircumstances(in: .active))
    }

    /// The letter goes by its own rules once the root shows that the couple ended.
    func hasAny(_ words: Words) async throws -> Bool {
        let queued = try await isQueued(words)
        return queued || photos.stagedMediaData(instanceID: words.photo) != nil
    }

    private func isQueued(_ words: Words) async throws -> Bool {
        try await queue.inFlightOperations(ownerUserID: owner, kind: .sendThreadMessage)
            .contains { $0.operation.clientID == words.message }
    }

    func operation() -> SyncClientOperation {
        SyncClientOperation(clientID: UUID(), clientSequence: 1)
    }

    /// One value, so that the feed can save exactly what is already on screen.
    private(set) lazy var paired = access(state(couple, .active, .active))

    func ended(_ end: RootAccessFallbackTests.End) -> RemoteAccessSnapshot {
        switch end {
        case .left: access(state(couple, .ended, .left, endedAt: 1_800_000_000))
        case .partnerLeft: access(state(couple, .ended, .endedNoticePending, endedAt: 1_800_000_000))
        case .banned:
            RemoteAccessSnapshot(
                userEntitlement: nil, coupleEntitlement: nil, relationshipState: nil, accountStatus: .banned
            )
        case .forgotten: access(nil)
        }
    }

    private func access(_ state: RemoteRelationshipState?) -> RemoteAccessSnapshot {
        let entitled = AccessSyncSnapshot.testPaired(ownerUserID: owner, coupleID: couple)
        return RemoteAccessSnapshot(
            userEntitlement: entitled.userEntitlement,
            coupleEntitlement: state?.isActiveRelationship == true ? entitled.coupleEntitlement : nil,
            relationshipState: state
        )
    }

    private func state(
        _ couple: UUID, _ status: RemoteRelationshipStatus, _ member: RemoteRelationshipMemberStatus,
        endedAt: TimeInterval? = nil
    ) -> RemoteRelationshipState {
        RemoteRelationshipState(
            coupleID: couple, relationshipStatus: status, memberStatus: member, acceptedInvite: false,
            partnerUserID: partner, partnerAccountName: nil, partnerProfilePhotoAssetID: nil, startedOn: "2026-06-24",
            endedAt: endedAt.map(Date.init(timeIntervalSince1970:)), deleteAfter: nil, endedNoticeSeenAt: nil
        )
    }

    private let partner = UUID()
}

/// Answers `access:get_access_snapshot` as the server would, or fails as without a connection.
actor AccessServer: AccessGateway {
    private var current: RemoteAccessSnapshot?

    func answer(_ access: RemoteAccessSnapshot) { current = access }
    func goOffline() { current = nil }

    // The protocol's calls go to a server, so they are async even where this fake answers at once.
    // swiftlint:disable async_without_await
    func loadAccessSnapshot() async throws -> RemoteAccessSnapshot {
        guard let current else { throw URLError(.notConnectedToInternet) }
        return current
    }

    func markRelationshipEndedNoticeSeen(coupleID _: UUID) async throws {}
    func markFirstDayFinished(coupleID _: UUID) async throws {}
    func markReunionCelebrationSeen(coupleID _: UUID) async throws {}
    // swiftlint:enable async_without_await
}
#endif
