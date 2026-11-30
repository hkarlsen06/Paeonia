import Foundation
import Testing
@testable import PaeoniaApp

struct LocationSnapshotRepositoryTests {
    @Test
    func ownLocationRepositoryReplacesStoredLocation() async throws {
        let store = try PaeoniaLocalStore(inMemory: true)
        let repository = SwiftDataOwnLocationSnapshotRepository(container: store.container)
        let ownerUserID = try #require(UUID(uuidString: "11111111-1111-1111-1111-111111111111"))
        let coupleID = try #require(UUID(uuidString: "22222222-2222-2222-2222-222222222222"))
        let first = OwnLocationSnapshot(
            ownerUserID: ownerUserID,
            coupleID: coupleID,
            location: LocationPoint(
                latitude: 59.91,
                longitude: 10.75,
                capturedAt: Date(timeIntervalSince1970: 100)
            ),
            source: .foregroundOpen,
            pendingOperationID: nil,
            updatedAt: Date(timeIntervalSince1970: 101)
        )
        let replacementOperationID = try #require(UUID(uuidString: "33333333-3333-3333-3333-333333333333"))
        let replacement = OwnLocationSnapshot(
            ownerUserID: ownerUserID,
            coupleID: coupleID,
            location: LocationPoint(
                latitude: 69.96,
                longitude: 23.27,
                accuracyMeters: 12,
                capturedAt: Date(timeIntervalSince1970: 200)
            ),
            source: .manualRefresh,
            pendingOperationID: replacementOperationID,
            updatedAt: Date(timeIntervalSince1970: 201)
        )

        try await repository.save(first)
        try await repository.save(replacement)

        let loaded = try await repository.load(ownerUserID: ownerUserID, coupleID: coupleID)
        #expect(loaded == replacement)
    }
}

struct LocationSharingPrimerStoreTests {
    @Test
    func responsePersistsPerUserAndRelationshipWithoutPlaintextIdentifiers() throws {
        let suiteName = "LocationSharingPrimerStoreTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let ownerUserID = locationTestUUID("11111111-1111-1111-1111-111111111111")
        let otherUserID = locationTestUUID("44444444-4444-4444-4444-444444444444")
        let coupleID = locationTestUUID("22222222-2222-2222-2222-222222222222")
        let otherCoupleID = locationTestUUID("55555555-5555-5555-5555-555555555555")
        let store = UserDefaultsLocationSharingPrimerStore(defaults: defaults)

        #expect(!store.hasResponded(ownerUserID: ownerUserID, coupleID: coupleID))
        store.markResponded(ownerUserID: ownerUserID, coupleID: coupleID)

        let restoredStore = UserDefaultsLocationSharingPrimerStore(defaults: defaults)
        #expect(restoredStore.hasResponded(ownerUserID: ownerUserID, coupleID: coupleID))
        #expect(!restoredStore.hasResponded(ownerUserID: otherUserID, coupleID: coupleID))
        #expect(!restoredStore.hasResponded(ownerUserID: ownerUserID, coupleID: otherCoupleID))

        let storedKeys = defaults.dictionaryRepresentation().keys.joined(separator: " ")
        #expect(!storedKeys.contains(ownerUserID.uuidString.lowercased()))
        #expect(!storedKeys.contains(coupleID.uuidString.lowercased()))
    }
}

struct LocationGatewayRequestEncodingTests {
    @Test
    func preferenceRequestEncodesNilConsentVersionAsNull() throws {
        let coupleID = try #require(UUID(uuidString: "22222222-2222-2222-2222-222222222222"))
        let request = UpdateLocationSharingPreferenceRequest(
            payload: LocationSharingOperationPayload(
                coupleID: coupleID,
                isEnabled: false,
                consentVersion: nil,
                source: .settingsToggle
            ),
            operation: try operation(id: "33333333-3333-3333-3333-333333333333")
        )

        let encoded = try JSONEncoder().encode(request)
        let json = try JSONSerialization.jsonObject(with: encoded)
        let object = try #require(json as? [String: Any])

        #expect(object.keys.contains("p_consent_version"))
        #expect(object["p_consent_version"] is NSNull)
        #expect(object["p_is_enabled"] as? Bool == false)
    }

    @Test
    func latestLocationRequestEncodesNilAccuracyAsNull() throws {
        let coupleID = try #require(UUID(uuidString: "22222222-2222-2222-2222-222222222222"))
        let request = UpdateLatestPartnerLocationRequest(
            payload: LatestPartnerLocationOperationPayload(
                coupleID: coupleID,
                location: LocationPoint(
                    latitude: 59,
                    longitude: 10,
                    capturedAt: Date(timeIntervalSince1970: 100)
                ),
                source: .manualRefresh
            ),
            operation: try operation(id: "33333333-3333-3333-3333-333333333333")
        )

        let encoded = try JSONEncoder().encode(request)
        let json = try JSONSerialization.jsonObject(with: encoded)
        let object = try #require(json as? [String: Any])

        #expect(object.keys.contains("p_accuracy_m"))
        #expect(object["p_accuracy_m"] is NSNull)
        #expect(object["p_source"] as? String == LocationSharingSource.manualRefresh.rawValue)
    }
}

struct LocationDisplayRecencyTests {
    private let capturedAt = Date(timeIntervalSince1970: 1_000)

    @Test func locationRemainsRecentBeforeTwentyFourHours() {
        let now = capturedAt.addingTimeInterval(24 * 60 * 60 - 1)

        #expect(LocationDisplayRecency.resolve(capturedAt: capturedAt, now: now) == .recent)
    }

    @Test func locationBecomesStaleAtTwentyFourHours() {
        let now = capturedAt.addingTimeInterval(24 * 60 * 60)

        #expect(LocationDisplayRecency.resolve(capturedAt: capturedAt, now: now) == .stale)
    }

    @Test func futureCaptureTimeDoesNotAppearStale() {
        #expect(LocationDisplayRecency.resolve(
            capturedAt: capturedAt.addingTimeInterval(60),
            now: capturedAt
        ) == .recent)
    }

    @Test func serverStaleStateWinsWhenDeviceClockIsBehind() {
        #expect(LocationDisplayRecency.resolve(
            capturedAt: capturedAt,
            now: capturedAt,
            wasStaleAtLastRefresh: true
        ) == .stale)
    }
}

struct RoutineLocationThrottleTests {
    private let oslo = LocationPoint(
        latitude: 59.9139,
        longitude: 10.7522,
        capturedAt: Date(timeIntervalSince1970: 1_000)
    )

    @Test func sendsWhenNoPreviousFix() {
        #expect(RoutineLocationThrottle.shouldSend(lastSent: nil, current: oslo))
    }

    @Test func skipsWhenRecentAndBarelyMoved() {
        let now = oslo.capturedAt.addingTimeInterval(30)
        // ~11 m away, about what GPS drifts standing still.
        let nearby = LocationPoint(latitude: 59.9140, longitude: 10.7522, capturedAt: now)
        #expect(!RoutineLocationThrottle.shouldSend(lastSent: oslo, current: nearby))
    }

    @Test func sendsWhenMovedEvenIfRecent() {
        let now = oslo.capturedAt.addingTimeInterval(5)
        // ~70 m away, a few seconds on a tram.
        let moved = LocationPoint(latitude: 59.9145, longitude: 10.7525, capturedAt: now)
        #expect(RoutineLocationThrottle.shouldSend(lastSent: oslo, current: moved))
    }

    @Test func sendsWhenFixIsStaleEvenIfStationary() {
        // A minute after the last fix, so the partner never sees an open phone's place grow old.
        let now = oslo.capturedAt.addingTimeInterval(60)
        let sameSpot = LocationPoint(latitude: oslo.latitude, longitude: oslo.longitude, capturedAt: now)
        #expect(RoutineLocationThrottle.shouldSend(lastSent: oslo, current: sameSpot))
    }

    /// The open app asks once a minute, and a position can come back a few seconds sooner
    /// after its check than the last one did. Held to a full minute, that check sent nothing
    /// and the partner's view of a still phone waited two minutes.
    @Test func sendsTheNextMinutesFixEvenWhenItCameBackSooner() {
        let now = oslo.capturedAt.addingTimeInterval(52)
        let sameSpot = LocationPoint(latitude: oslo.latitude, longitude: oslo.longitude, capturedAt: now)
        #expect(RoutineLocationThrottle.shouldSend(lastSent: oslo, current: sameSpot))
    }

    /// iOS can hand back the same cached fix when the phone stands still. Judged by the
    /// clock, it was sent again at every check with its old time.
    @Test func skipsTheSameFixHandedBackAgain() {
        #expect(!RoutineLocationThrottle.shouldSend(lastSent: oslo, current: oslo))
    }
}
