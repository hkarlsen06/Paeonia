import Foundation
import Testing
@testable import PaeoniaApp

/// Sharing choices racing a GPS fix, queued location uploads, and the live feed.
@MainActor
struct LocationSharingFlowTests {
    private let ownerUserID = flowUUID("11111111-1111-1111-1111-111111111111")
    private let coupleID = flowUUID("22222222-2222-2222-2222-222222222222")

    /// Turning sharing off while a refresh waits for a GPS fix used to be
    /// dropped silently (the switch snapped back on), and the refresh then
    /// queued the location anyway.
    @Test func turningSharingOffWinsOverARefreshWaitingForGPS() async throws {
        let visibilityStore = InMemoryLocationVisibilityRepository()
        let ownLocationStore = InMemoryOwnLocationSnapshotRepository()
        let pendingStore = InMemoryPendingSyncOperationRepository()
        try await visibilityStore.setViewerSharingEnabled(
            ownerUserID: ownerUserID,
            coupleID: coupleID,
            isEnabled: true,
            updatedAt: Date(timeIntervalSince1970: 100)
        )
        let capture = ControlledLocationCapture(authorizationState: .authorized)
        let viewModel = makeViewModel(
            visibilityStore: visibilityStore,
            ownLocationStore: ownLocationStore,
            pendingStore: pendingStore,
            capture: capture
        )
        await viewModel.configure(identity: identity)
        #expect(viewModel.sharingEnabled)

        let refresh = Task { await viewModel.refreshOwnLocationIfSharingEnabled(source: .manualRefresh) }
        await capture.waitUntilRequested()

        await viewModel.setSharingEnabled(false)
        #expect(!viewModel.sharingEnabled)

        capture.finish(with: .success(sampleLocation))
        await refresh.value

        let queued = try await pendingStore.readyOperations(ownerUserID: ownerUserID, limit: 10, now: Date())
        #expect(queued.map(\.operationKind) == [.updateLocationSharingPreference])
        #expect(try await ownLocationStore.load(ownerUserID: ownerUserID, coupleID: coupleID) == nil)
        #expect(!viewModel.sharingEnabled)
        #expect(viewModel.notice == nil)
    }

    @Test func denyingPermissionLeavesRemovalPendingUntilTheServerConfirmsIt() async throws {
        let visibility = InMemoryLocationVisibilityRepository()
        let pending = InMemoryPendingSyncOperationRepository()
        let capture = ControlledLocationCapture(authorizationState: .denied)
        try await visibility.setViewerSharingEnabled(
            ownerUserID: ownerUserID, coupleID: coupleID, isEnabled: true, updatedAt: .now, isPendingConfirmation: false
        )
        let model = makeViewModel(visibilityStore: visibility, pendingStore: pending, capture: capture)
        await model.configure(identity: identity)
        #expect(model.mapState == .locationUpdatesStopped)
        #expect(model.sharingEnabled)

        await model.setSharingEnabled(false)
        #expect(model.mapState == .removingLocation)
        #expect(model.locationRemoval == .pending)

        // Relaunch with a cached off switch and the persisted request, but no in-memory choice.
        let cache = InMemoryLocationVisibilityRepository()
        let saved = try #require(try await visibility.load(ownerUserID: ownerUserID, coupleID: coupleID))
        try await cache.save(saved)
        let reopened = makeViewModel(visibilityStore: cache, pendingStore: pending, capture: capture)
        await reopened.configure(identity: identity)
        #expect(reopened.locationRemoval == .pending)
        let removal = try #require(try await pending.inFlightOperations(
            ownerUserID: ownerUserID, kind: .updateLocationSharingPreference
        ).first)

        try await cache.confirmViewerSharing(
            ownerUserID: ownerUserID, coupleID: coupleID, choice: false, updatedAt: .now, otherChoicesPending: false
        )
        try await pending.markSucceeded(clientOperationID: removal.operation.id, at: .now)
        await reopened.reload()
        #expect(reopened.locationRemoval == .confirmed)
        #expect(reopened.mapState == .locationAccessOff)

        await reopened.configure(identity: LocationIdentity(currentUserID: UUID(), coupleID: UUID()))
        #expect(reopened.locationRemoval == nil)
    }

    /// Locations queued while offline used to replay one by one. Only the
    /// latest position matters, so a newer one replaces older queued ones.
    @Test func newerLocationReplacesOlderQueuedOnes() async throws {
        let pendingStore = InMemoryPendingSyncOperationRepository()
        let viewModel = try await sharingViewModel(pendingStore: pendingStore)

        for _ in 0..<3 {
            await viewModel.refreshOwnLocationIfSharingEnabled(source: .manualRefresh)
        }

        let queued = try await pendingStore.inFlightOperations(
            ownerUserID: ownerUserID,
            kind: .updateLatestPartnerLocation
        )
        #expect(queued.count == 1)
    }

    /// An upload already on its way is left alone; only queued ones are dropped.
    @Test func locationAlreadySendingIsNotDropped() async throws {
        let pendingStore = InMemoryPendingSyncOperationRepository()
        let viewModel = try await sharingViewModel(pendingStore: pendingStore)
        await viewModel.refreshOwnLocationIfSharingEnabled(source: .manualRefresh)
        let sending = try #require(try await pendingStore.inFlightOperations(
            ownerUserID: ownerUserID,
            kind: .updateLatestPartnerLocation
        ).first)
        try await pendingStore.markSending(clientOperationID: sending.operation.id, at: Date())

        await viewModel.refreshOwnLocationIfSharingEnabled(source: .manualRefresh)

        let queued = try await pendingStore.inFlightOperations(
            ownerUserID: ownerUserID,
            kind: .updateLatestPartnerLocation
        )
        #expect(queued.count == 2)
        #expect(queued.contains { $0.operation.id == sending.operation.id })
        for item in queued {
            #expect(item.coupleID == coupleID)
            let data = try #require(item.requestData)
            let fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
            #expect(fields == ["coupleID": coupleID.uuidString])
        }
    }

    /// A privacy purge deletes the snapshot rows, so their unconfirmed choices
    /// must go too, or they would override the server after the next sign-in.
    @Test func purgeForgetsOnlyThatUsersUnconfirmedChoices() {
        let ledger = PendingSharingChoiceLedger()
        let otherUserID = flowUUID("44444444-4444-4444-4444-444444444444")
        let ownKey = LocalLocationVisibilitySnapshot.storageKey(ownerUserID: ownerUserID, coupleID: coupleID)
        let otherKey = LocalLocationVisibilitySnapshot.storageKey(ownerUserID: otherUserID, coupleID: coupleID)
        ledger.withChoices { choices in
            choices[ownKey] = true
            choices[otherKey] = false
        }

        ledger.removeChoices(ownerUserID: ownerUserID)

        #expect(ledger.withChoices { $0 } == [otherKey: false])
    }

    // MARK: - Helpers

    private var identity: LocationIdentity {
        LocationIdentity(currentUserID: ownerUserID, coupleID: coupleID)
    }

    private var sampleLocation: LocationPoint {
        LocationPoint(latitude: 59.91, longitude: 10.75, capturedAt: Date(timeIntervalSince1970: 500))
    }

    /// A configured view model that already shares and gets a fix right away.
    private func sharingViewModel(
        pendingStore: InMemoryPendingSyncOperationRepository
    ) async throws -> LocationMapViewModel {
        let visibilityStore = InMemoryLocationVisibilityRepository()
        try await visibilityStore.setViewerSharingEnabled(
            ownerUserID: ownerUserID,
            coupleID: coupleID,
            isEnabled: true,
            updatedAt: Date(timeIntervalSince1970: 100)
        )
        let capture = ControlledLocationCapture(authorizationState: .authorized)
        capture.immediateResult = .success(sampleLocation)
        let viewModel = makeViewModel(visibilityStore: visibilityStore, pendingStore: pendingStore, capture: capture)
        await viewModel.configure(identity: identity)
        return viewModel
    }

    private func makeViewModel(
        visibilityStore: InMemoryLocationVisibilityRepository = InMemoryLocationVisibilityRepository(),
        ownLocationStore: InMemoryOwnLocationSnapshotRepository = InMemoryOwnLocationSnapshotRepository(),
        pendingStore: InMemoryPendingSyncOperationRepository = InMemoryPendingSyncOperationRepository(),
        capture: ControlledLocationCapture
    ) -> LocationMapViewModel {
        LocationMapViewModel(
            visibilityStore: visibilityStore,
            ownLocationStore: ownLocationStore,
            pendingOperationStore: pendingStore,
            operationProvider: FlowOperationProvider(),
            locationCapture: capture
        )
    }
}

/// A location capture the test answers by hand. `immediateResult` answers at
/// once; otherwise the request waits for `finish(with:)`.
@MainActor
private final class ControlledLocationCapture: ForegroundLocationCapturing {
    var authorizationState: ForegroundLocationAuthorizationState
    /// What iOS reports once the system prompt was answered.
    var authorizationAfterRequest: ForegroundLocationAuthorizationState?
    var immediateResult: Result<LocationPoint, any Error>?
    private var continuation: CheckedContinuation<LocationPoint, any Error>?

    init(authorizationState: ForegroundLocationAuthorizationState) {
        self.authorizationState = authorizationState
    }

    func captureCurrentLocation() async throws -> LocationPoint {
        if let immediateResult {
            return try immediateResult.get()
        }
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
        }
    }

    func waitUntilRequested() async {
        while continuation == nil {
            await Task.yield()
        }
    }

    func finish(with result: Result<LocationPoint, any Error>) {
        if let authorizationAfterRequest {
            authorizationState = authorizationAfterRequest
        }
        continuation?.resume(with: result)
        continuation = nil
    }
}

private final class FlowOperationProvider: SyncClientOperationProviding {
    private var sequence: Int64 = 0

    func makeOperation() -> SyncClientOperation {
        sequence += 1
        return SyncClientOperation(
            id: UUID(),
            clientID: flowUUID("99999999-9999-9999-9999-999999999999"),
            clientSequence: sequence,
            localCreatedAt: Date(timeIntervalSince1970: TimeInterval(sequence))
        )
    }
}

private func flowUUID(_ rawValue: String) -> UUID {
    guard let uuid = UUID(uuidString: rawValue) else {
        preconditionFailure("Invalid test UUID: \(rawValue)")
    }
    return uuid
}

extension LocationSharingFlowTests {
    // MARK: - Checks while open

    /// What `LocationUpdateController` does once a minute while the app is open.
    private func checkWhileOpen(
        _ viewModel: LocationMapViewModel,
        _ capture: ControlledLocationCapture,
        finding location: LocationPoint
    ) async {
        capture.immediateResult = .success(location)
        await viewModel.refreshOwnLocationIfSharingEnabled(source: .foregroundOpen, mayPromptForAuthorization: false)
    }

    @Test func checkWhileOpenSendsAMoveButNotTheSameSpotAgain() async throws {
        let visibilityStore = InMemoryLocationVisibilityRepository()
        let ownLocationStore = InMemoryOwnLocationSnapshotRepository()
        try await visibilityStore.setViewerSharingEnabled(
            ownerUserID: ownerUserID,
            coupleID: coupleID,
            isEnabled: true,
            updatedAt: Date(timeIntervalSince1970: 100)
        )
        let capture = ControlledLocationCapture(authorizationState: .authorized)
        let viewModel = makeViewModel(
            visibilityStore: visibilityStore,
            ownLocationStore: ownLocationStore,
            capture: capture
        )
        await viewModel.configure(identity: identity)
        let start = Date()
        let stored = { try await ownLocationStore.load(ownerUserID: self.ownerUserID, coupleID: self.coupleID) }

        let first = LocationPoint(latitude: 59.91, longitude: 10.75, capturedAt: start)
        await checkWhileOpen(viewModel, capture, finding: first)
        #expect(try await stored()?.location.latitude == 59.91)

        // About 10 m away a few seconds later: nothing new to send.
        await checkWhileOpen(
            viewModel,
            capture,
            finding: LocationPoint(latitude: 59.9101, longitude: 10.75, capturedAt: start.addingTimeInterval(5))
        )
        #expect(try await stored()?.location.latitude == 59.91)

        // About 4 km away: sent right away.
        await checkWhileOpen(
            viewModel,
            capture,
            finding: LocationPoint(latitude: 59.95, longitude: 10.75, capturedAt: start.addingTimeInterval(10))
        )
        #expect(try await stored()?.location.latitude == 59.95)
        #expect(try await stored()?.pendingOperationID != nil)
    }

    /// The map used to show only the last sent place, so on a tram your own avatar
    /// stood still and then jumped 250 m at a time.
    @Test func checkWhileOpenSendsAMoveAndMovesYourPlace() async throws {
        let visibilityStore = InMemoryLocationVisibilityRepository()
        let ownLocationStore = InMemoryOwnLocationSnapshotRepository()
        try await visibilityStore.save(LocationVisibilitySnapshot(
            ownerUserID: ownerUserID,
            coupleID: coupleID,
            viewerUserID: ownerUserID,
            partnerUserID: flowUUID("33333333-3333-3333-3333-333333333333"),
            visibilityState: .visible,
            viewerSharingEnabled: true,
            partnerSharingEnabled: true,
            partnerLocation: LocationPoint(latitude: 59.92, longitude: 10.76, capturedAt: Date()),
            partnerLocationIsStale: false,
            updatedAt: Date(),
            refreshedAt: Date()
        ))
        let capture = ControlledLocationCapture(authorizationState: .authorized)
        let viewModel = makeViewModel(
            visibilityStore: visibilityStore,
            ownLocationStore: ownLocationStore,
            capture: capture
        )
        await viewModel.configure(identity: identity)
        let start = Date()
        let first = LocationPoint(latitude: 59.91, longitude: 10.75, capturedAt: start)
        await checkWhileOpen(viewModel, capture, finding: first)

        // About 50 m on, a few seconds later, as on a tram.
        let moved = LocationPoint(latitude: 59.9105, longitude: 10.75, capturedAt: start.addingTimeInterval(5))
        await checkWhileOpen(viewModel, capture, finding: moved)

        let sent = try await ownLocationStore.load(ownerUserID: ownerUserID, coupleID: coupleID)
        #expect(sent?.location == moved)
        guard case let .ready(current, _, _) = viewModel.mapState else {
            Issue.record("Expected the map, got \(viewModel.mapState)")
            return
        }
        #expect(current == moved)
    }

    @Test func checkWhileOpenSendsNothingWhileNotSharing() async throws {
        let ownLocationStore = InMemoryOwnLocationSnapshotRepository()
        let capture = ControlledLocationCapture(authorizationState: .authorized)
        let viewModel = makeViewModel(ownLocationStore: ownLocationStore, capture: capture)
        await viewModel.configure(identity: identity)

        await checkWhileOpen(viewModel, capture, finding: sampleLocation)

        #expect(try await ownLocationStore.load(ownerUserID: ownerUserID, coupleID: coupleID) == nil)
    }
}
