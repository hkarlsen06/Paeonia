import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

private let locationPair = EncryptionFixture.Pair()
let liveOwnerID = locationPair.alice.id
let liveCoupleID = locationPair.couple
let livePartnerID = locationPair.bob.id

private func locationMember(_ member: EncryptionFixture.Member) -> PaeoniaEncryption {
    let retries = ContentRetryStore(directory: URL.temporaryDirectory.appending(path: UUID().uuidString))
    let encryption = PaeoniaEncryption(retries: retries)
    encryption.install(locationPair.session(for: member))
    return encryption
}

func liveLocationService(_ transport: PushTransport) -> LiveQueryService {
    LiveQueryService(transport: transport, encryption: locationMember(locationPair.alice))
}

func visibilityRowJSON(
    state: String = "visible",
    viewerSharing: Bool = true,
    partnerSharing: Bool = true,
    capturedAt: String? = "2026-05-01T10:00:00.000Z",
    serverStale: Bool = false
) throws -> String {
    var row: [String: Any] = [
        "couple_id": liveCoupleID.uuidString, "viewer_user_id": liveOwnerID.uuidString,
        "partner_user_id": livePartnerID.uuidString, "visibility_state": state,
        "viewer_sharing_enabled": viewerSharing, "partner_sharing_enabled": partnerSharing,
        "partner_location_is_stale": serverStale, "updated_at": "2026-05-01T10:00:01.000Z"
    ]
    if let capturedAt {
        row["partner_location_captured_at"] = capturedAt
        row["partner_location_fix"] = try signedPartnerFix(at: capturedAt)
    }
    let data = try JSONSerialization.data(withJSONObject: [row])
    return try #require(String(data: data, encoding: .utf8))
}

private func signedPartnerFix(at capturedAt: String) throws -> [String: Any] {
    let partner = locationMember(locationPair.bob)
    defer { try? partner.purge() }
    let operation = UUID().uuidString
    let path = "location:update_latest_partner_location"
    let args: [String: Any] = [
        "p_expected_owner_id": livePartnerID.uuidString, "p_expected_couple_id": liveCoupleID.uuidString,
        "p_couple_id": liveCoupleID.uuidString, "p_client_operation_id": operation,
        "p_latitude": 59.91, "p_longitude": 10.75, "p_captured_at": capturedAt
    ]
    let request = try JSONSerialization.data(withJSONObject: ["path": path, "args": args])
    let sealed = try ContentWire.request(request, path: path, encryption: partner)
    let envelope = try #require(JSONSerialization.jsonObject(with: sealed) as? [String: Any])
    let payload = try #require(envelope["args"] as? [String: Any])
    #expect(payload["p_latitude"] == nil && payload["p_longitude"] == nil)
    return [
        "couple_id": liveCoupleID.uuidString, "user_id": livePartnerID.uuidString,
        "captured_at": capturedAt, "client_operation_id": operation,
        "sealed_fix": try #require(payload["p_sealed_fix"] as? String)
    ]
}

/// A transport the test pushes values into, like the server pushing a query update.
final class PushTransport: LiveQueryTransport, @unchecked Sendable {
    private let open = LockedBox<AsyncThrowingStream<LiveTransportEvent, any Error>.Continuation?>(nil)
    let openedPaths = LockedBox<[String]>([])
    let openedArgs = LockedBox<[[String: String]]>([])

    func updates(path: String, args: [String: String]) -> AsyncThrowingStream<LiveTransportEvent, any Error> {
        openedPaths.mutate { $0.append(path) }
        openedArgs.mutate { $0.append(args) }
        return AsyncThrowingStream { continuation in
            open.mutate { $0 = continuation }
        }
    }

    func push(_ json: String) async {
        _ = await waitUntil { open.value != nil }
        open.value?.yield(.value(Data(json.utf8)))
    }
}

struct LocationVisibilityLiveFeedTests {
    private func stored(in store: InMemoryLocationVisibilityRepository) async -> LocationVisibilitySnapshot? {
        (try? await store.load(ownerUserID: liveOwnerID, coupleID: liveCoupleID))
    }

    private func makeFeed(
        store: InMemoryLocationVisibilityRepository,
        pending: InMemoryPendingSyncOperationRepository = InMemoryPendingSyncOperationRepository()
    ) -> LocationVisibilityLiveFeed {
        LocationVisibilityLiveFeed(visibilityStore: store, pendingOperationStore: pending)
    }

    @Test func writesTheStoreForEveryValue() async throws {
        let transport = PushTransport()
        let store = InMemoryLocationVisibilityRepository()
        let session = SyncSession(userID: liveOwnerID, activeCoupleID: liveCoupleID)
        let task = Task {
            await makeFeed(store: store).run(session: session, live: liveLocationService(transport))
        }

        try await transport.push(visibilityRowJSON(state: "not_sharing", partnerSharing: false, capturedAt: nil))
        let notSharing = await waitUntil {
            await stored(in: store)?.visibilityState == .notSharing
        }
        #expect(notSharing)

        try await transport.push(visibilityRowJSON())
        let visible = await waitUntil {
            let current = await stored(in: store)
            return current?.visibilityState == .visible && current?.partnerLocation != nil
        }
        #expect(visible)

        try await transport.push(visibilityRowJSON(state: "relationship_ended", capturedAt: nil))
        let ended = await waitUntil {
            await stored(in: store)?.visibilityState == .relationshipEnded
        }
        #expect(ended)

        #expect(transport.openedPaths.value == ["location:get_partner_location_visibility"])
        #expect(transport.openedArgs.value == [["p_couple_id": "\"\(liveCoupleID.uuidString.lowercased())\""]])
        task.cancel()
        await task.value
    }

    @Test func returnsAtOnceWithoutAnActiveCouple() async {
        let transport = PushTransport()
        let session = SyncSession(userID: liveOwnerID, activeCoupleID: nil)

        await makeFeed(store: InMemoryLocationVisibilityRepository())
            .run(session: session, live: liveLocationService(transport))

        #expect(transport.openedPaths.value.isEmpty)
    }

    @Test func keepsAnUnsentSharingChoiceWhenAPartnerUpdateArrives() async throws {
        let transport = PushTransport()
        let store = InMemoryLocationVisibilityRepository()
        let pending = InMemoryPendingSyncOperationRepository()
        try await store.setViewerSharingEnabled(
            ownerUserID: liveOwnerID,
            coupleID: liveCoupleID,
            isEnabled: false,
            updatedAt: Date(timeIntervalSince1970: 100)
        )
        try await pending.enqueue(PendingSyncOperationRequest(
            ownerUserID: liveOwnerID,
            operation: SyncClientOperation(
                id: UUID(),
                clientID: UUID(),
                clientSequence: 1,
                localCreatedAt: Date(timeIntervalSince1970: 100)
            ),
            operationKind: .updateLocationSharingPreference,
            idempotencyScope: "test-location-preference"
        ))
        let session = SyncSession(userID: liveOwnerID, activeCoupleID: liveCoupleID)
        let task = Task {
            await makeFeed(store: store, pending: pending)
                .run(session: session, live: liveLocationService(transport))
        }

        // The server still says sharing is on, because our opt-out has not been sent.
        try await transport.push(visibilityRowJSON(viewerSharing: true))
        let arrived = await waitUntil {
            await stored(in: store)?.partnerUserID == livePartnerID
        }
        let current = await stored(in: store)

        #expect(arrived)
        #expect(current?.viewerSharingEnabled == false)
        #expect(current?.partnerLocation == nil)
        task.cancel()
        await task.value
    }
}

@MainActor
struct LocationLiveReloadTests {
    private func snapshot(
        state: PartnerLocationVisibilityState,
        capturedAt: Date,
        serverStale: Bool = false
    ) -> LocationVisibilitySnapshot {
        LocationVisibilitySnapshot(
            ownerUserID: liveOwnerID,
            coupleID: liveCoupleID,
            viewerUserID: liveOwnerID,
            partnerUserID: livePartnerID,
            visibilityState: state,
            viewerSharingEnabled: true,
            partnerSharingEnabled: true,
            partnerLocation: LocationPoint(latitude: 59.91, longitude: 10.75, capturedAt: capturedAt),
            partnerLocationIsStale: serverStale,
            updatedAt: Date(),
            refreshedAt: Date()
        )
    }

    private func ownLocation() -> OwnLocationSnapshot {
        OwnLocationSnapshot(
            ownerUserID: liveOwnerID,
            coupleID: liveCoupleID,
            location: LocationPoint(latitude: 60, longitude: 11, capturedAt: Date()),
            source: .foregroundOpen,
            pendingOperationID: nil,
            updatedAt: Date()
        )
    }

    @Test func computesStalenessFromCaptureTimeNotTheServerFlag() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let own = ownLocation()
        let recentButFlagged = snapshot(
            state: .visible,
            capturedAt: now.addingTimeInterval(-60),
            serverStale: true
        )
        let oldButUnflagged = snapshot(
            state: .visible,
            capturedAt: now.addingTimeInterval(-25 * 60 * 60),
            serverStale: false
        )

        let recent = LocationMapViewModel.resolveMapState(visibility: recentButFlagged, ownLocation: own, now: now)
        let old = LocationMapViewModel.resolveMapState(visibility: oldButUnflagged, ownLocation: own, now: now)

        guard case let .ready(_, _, recentStale) = recent, case let .ready(_, _, oldStale) = old else {
            Issue.record("Expected ready states")
            return
        }
        #expect(!recentStale)
        #expect(oldStale)
    }
}
