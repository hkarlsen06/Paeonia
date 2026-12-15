import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct HomeVisitProximityTests {
    private let pair = EncryptionFixture.Pair()
    private let now = Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded(.down))

    private func point(age: TimeInterval = 0, accuracy: Double? = 15, latitude: Double = 59.910) -> LocationPoint {
        LocationPoint(
            latitude: latitude, longitude: 10.75, accuracyMeters: accuracy, capturedAt: now.addingTimeInterval(-age)
        )
    }

    private func own(_ point: LocationPoint, pending: Bool = false) -> OwnLocationSnapshot {
        OwnLocationSnapshot(
            ownerUserID: pair.alice.id, coupleID: pair.couple, location: point, source: .manualRefresh,
            pendingOperationID: pending ? UUID() : nil, updatedAt: now
        )
    }

    private func visible(
        _ position: LocationPoint, state: PartnerLocationVisibilityState = .visible, viewer: Bool = true,
        partner: Bool = true, paused: Bool = false, stale: Bool = false
    ) -> LocationVisibilitySnapshot {
        LocationVisibilitySnapshot(
            ownerUserID: pair.alice.id, coupleID: pair.couple, viewerUserID: pair.alice.id, partnerUserID: pair.bob.id,
            visibilityState: state, viewerSharingEnabled: viewer, partnerSharingEnabled: partner,
            partnerLocation: position, partnerLocationIsStale: stale, updatedAt: now, refreshedAt: now,
            viewerPausedUntil: paused ? now.addingTimeInterval(3_600) : nil
        )
    }

    private func expiry(_ mine: OwnLocationSnapshot, _ theirs: LocationVisibilitySnapshot) -> Date? {
        let map = LocationMapViewModel.resolveMapState(visibility: theirs, ownLocation: mine, now: now)
        return LocationMapViewModel.nearbyVisitExpiry(
            on: map, visibility: theirs, own: mine, for: pair.session(for: pair.alice).identity, at: now
        )
    }

    private func remainingMilliseconds(_ mine: OwnLocationSnapshot, _ theirs: LocationVisibilitySnapshot) -> Int? {
        expiry(mine, theirs).map { Int(($0.timeIntervalSince(now) * 1_000).rounded()) }
    }

    @Test func onlyConfirmedMutuallySharedPositionsQualify() {
        let here = point()
        let current = own(here)
        #expect(remainingMilliseconds(current, visible(here)) == 3_600_001)
        #expect(expiry(own(here, pending: true), visible(here)) == nil)
        #expect(expiry(current, visible(here, viewer: false)) == nil)
        #expect(expiry(current, visible(here, partner: false)) == nil)
        #expect(expiry(current, visible(here, paused: true)) == nil)
        #expect(expiry(current, visible(here, stale: true)) == nil)
        for state in [PartnerLocationVisibilityState.disabled, .notSharing, .viewerPaused,
                      .relationshipEnded, .unknown("blocked")] {
            #expect(expiry(current, visible(here, state: state)) == nil)
        }
    }

    @Test func earlierDeadlineWinsAndOnlyTheMapsTogetherDistanceQualifies() {
        let here = own(point())
        #expect(remainingMilliseconds(here, visible(point(age: 43_100))) == 100_001)
        #expect(remainingMilliseconds(own(point(age: 3_600)), visible(point())) == 1)
        #expect(expiry(own(point(age: 3_600.001)), visible(point())) == nil)
        #expect(expiry(here, visible(point(age: 43_200.001))) == nil)
        #expect(expiry(own(point(age: -300)), visible(point(age: -300))) != nil)
        #expect(expiry(here, visible(point(age: -300.001))) == nil)
        #expect(expiry(here, visible(point(accuracy: 500))) != nil)
        #expect(expiry(here, visible(point(accuracy: 501))) == nil)
        #expect(expiry(own(point(accuracy: nil)), visible(point())) == nil)
        #expect(expiry(here, visible(point(latitude: 59.9105))) != nil)
        #expect(expiry(here, visible(point(latitude: 59.912))) == nil)
    }

    private func model(
        _ visibility: InMemoryLocationVisibilityRepository, _ positions: InMemoryOwnLocationSnapshotRepository,
        _ capture: CountingLocationCapture
    ) -> LocationMapViewModel {
        LocationMapViewModel(
            visibilityStore: visibility, ownLocationStore: positions,
            pendingOperationStore: InMemoryPendingSyncOperationRepository(),
            operationProvider: UniqueOperationProvider(),
            locationCapture: capture
        )
    }

    @Test(arguments: [ForegroundLocationAuthorizationState.authorized, .notDetermined, .denied])
    func needsPermissionAndTheCurrentSession(_ permission: ForegroundLocationAuthorizationState) async throws {
        let visibility = InMemoryLocationVisibilityRepository()
        let positions = InMemoryOwnLocationSnapshotRepository()
        let capture = CountingLocationCapture(authorizationState: permission)
        let model = model(visibility, positions, capture)
        let encryption = PaeoniaEncryption()
        let owner = pair.alice.id
        let partner = pair.bob.id
        let couple = pair.couple
        func deadline(_ userID: UUID?, _ coupleID: UUID?, _ partnerID: UUID?) -> Date? {
            model.nearbyVisitExpiry(
                userID: userID, coupleID: coupleID, partnerID: partnerID, at: now, encryption: encryption
            )
        }
        try await visibility.save(visible(point()))
        try await positions.save(own(point()))
        await model.configure(identity: LocationIdentity(currentUserID: owner, coupleID: couple))
        #expect(deadline(owner, couple, partner) == nil)
        encryption.install(pair.session(for: pair.alice))
        guard permission == .authorized else {
            #expect(deadline(owner, couple, partner) == nil)
            #expect(capture.requestCount == 0)
            return
        }
        #expect(deadline(owner, couple, partner) != nil)
        #expect(deadline(owner, UUID(), partner) == nil)
        #expect(deadline(owner, couple, UUID()) == nil)
        #expect(deadline(nil, couple, partner) == nil)
        encryption.install(pair.session(for: pair.bob))
        #expect(deadline(owner, couple, partner) == nil)
        encryption.install(pair.session(for: pair.alice))
        try await positions.save(own(point(), pending: true))
        await model.reload()
        #expect(deadline(owner, couple, partner) == nil)
        try await positions.save(own(point()))
        await model.reload()
        #expect(deadline(owner, couple, partner) != nil)
        encryption.lock()
        #expect(deadline(owner, couple, partner) == nil)
        #expect(capture.requestCount == 0)
    }
}
