import Foundation
import Synchronization
import Testing
@testable import PaeoniaApp

struct LockedLocationWithdrawalTests {
    @Test func interruptedWithdrawalOnlyResendsTheSameDisable() async throws {
        let fixture = WithdrawalFixture()
        let disable = fixture.request()
        try await fixture.store.enqueue(disable)
        try await fixture.store.markSending(clientOperationID: disable.operation.id, at: Date())
        let other = fixture.request(owner: UUID())
        let positive = fixture.request(couple: UUID(), enabled: true)
        for write in [
            other, positive, fixture.request(kind: .updateLatestPartnerLocation),
            fixture.request(kind: .sendThreadMessage)
        ] {
            try await fixture.store.enqueue(write)
        }
        let submitted = Mutex<[UUID]>([])
        let endpoint = LockedLocationWithdrawal.Endpoint(
            currentCouple: { fixture.couple },
            submit: { owner, choice, operation in
                #expect(owner == fixture.owner)
                #expect(choice.coupleID == fixture.couple)
                #expect(!choice.isEnabled && choice.pausedUntil == nil && choice.consentVersion == nil)
                #expect(operation == disable.operation)
                submitted.withLock { $0.append(operation.id) }
                return fixture.response()
            }
        )
        async let first: Void = fixture.run(endpoint)
        async let second: Void = fixture.run(endpoint)
        _ = await (first, second)
        #expect(submitted.withLock { $0 } == [disable.operation.id])
        #expect(try await fixture.pending().map(\.operation.id) == [positive.operation.id])
        let otherRows = try await fixture.store.inFlightOperations(
            ownerUserID: other.ownerUserID, kind: .updateLocationSharingPreference
        )
        #expect(otherRows.count == 1)
        let untouched = try await fixture.store.readyOperations(
            ownerUserID: fixture.owner, limit: 10, now: .distantFuture
        )
        #expect(untouched.count == 3)
        #expect(untouched.allSatisfy { $0.status == .queued && $0.attemptCount == 0 })
    }

    @Test func noLookupForGPSDraftOptInPauseExtraContentOrPreviousCouple() async throws {
        let fixture = WithdrawalFixture()
        for write in [
            fixture.request(kind: .updateLatestPartnerLocation),
            fixture.request(kind: .sendThreadMessage),
            fixture.request(couple: UUID()),
            fixture.request(owner: UUID()),
            fixture.request(enabled: true),
            fixture.request(pausedUntil: .distantFuture),
            fixture.request(consent: "Synthetic text")
        ] {
            try await fixture.store.enqueue(write)
            await fixture.run(fixture.rejectedEndpoint())
        }
    }

    @Test func aMoreRecentOptInPreventsWithdrawalReplay() async throws {
        let fixture = WithdrawalFixture()
        try await fixture.store.enqueue(fixture.request())
        try await fixture.store.enqueue(fixture.request(enabled: true, sequence: 2))
        await fixture.run(fixture.rejectedEndpoint())
        #expect(try await fixture.pending().count == 2)
    }

    @Test func aServerDelayIsHonoredWhileAKeyWaitCanResumeAtLaunch() async throws {
        let fixture = WithdrawalFixture()
        let write = fixture.request()
        try await fixture.store.enqueue(write)
        try await fixture.store.markRetryableFailure(
            clientOperationID: write.operation.id, failure: .retryLater, nextRetryAt: .distantFuture, at: Date()
        )
        await fixture.run(fixture.rejectedEndpoint())
        try await fixture.store.markRetryableFailure(
            clientOperationID: write.operation.id, failure: .awaitingAccess(afterSending: false),
            nextRetryAt: .distantFuture, at: Date()
        )
        await fixture.run(LockedLocationWithdrawal.Endpoint(
            currentCouple: { fixture.couple }, submit: { _, _, _ in fixture.response() }
        ))
        #expect(try await fixture.pending().isEmpty)
    }

    @Test func cancellationOrAccountSwitchDuringTheLookupStopsTheMutation() async throws {
        let fixture = WithdrawalFixture()
        let disable = fixture.request()
        try await fixture.store.enqueue(disable)
        await fixture.run(fixture.rejectedEndpoint(lookup: { UUID() }))
        await fixture.run(fixture.rejectedEndpoint(), current: { false })
        let current = Mutex(true)
        await fixture.run(fixture.rejectedEndpoint(lookup: {
            current.withLock { $0 = false }
            return fixture.couple
        }), current: { current.withLock { $0 } })
        #expect(try await fixture.pending().first?.operation == disable.operation)
        await fixture.run(fixture.rejectedEndpoint(lookup: {
            try await fixture.store.markTerminalFailure(
                clientOperationID: disable.operation.id, errorDescription: "Superseded", at: Date()
            )
            return fixture.couple
        }))
        #expect(try await fixture.pending().isEmpty)
    }

    @Test func onlyAConfirmedMatchingWithdrawalCompletesTheWrite() async throws {
        let fixture = WithdrawalFixture()
        let disable = fixture.request()
        try await fixture.store.enqueue(disable)
        var paused = fixture.response()
        paused.pausedUntil = .distantFuture
        for response in [
            nil, paused, fixture.response(owner: UUID()), fixture.response(couple: UUID()),
            fixture.response(enabled: true)
        ] {
            let endpoint = LockedLocationWithdrawal.Endpoint(
                currentCouple: { fixture.couple }, submit: { _, _, _ in response }
            )
            await fixture.run(endpoint)
            let remaining = try #require(try await fixture.pending().first)
            #expect(remaining.operation == disable.operation)
            #expect(remaining.attemptCount == 0)
        }
        await fixture.run(LockedLocationWithdrawal.Endpoint(
            currentCouple: { fixture.couple }, submit: { _, _, _ in throw URLError(.notConnectedToInternet) }
        ))
        #expect(try await fixture.pending().first?.operation == disable.operation)
    }
}

private nonisolated struct WithdrawalFixture: Sendable {
    let owner = UUID()
    let couple = UUID()
    let store = InMemoryPendingSyncOperationRepository()
    let drain = LockedLocationWithdrawal()

    func request(
        owner: UUID? = nil,
        couple: UUID? = nil,
        enabled: Bool = false,
        consent: String? = nil,
        pausedUntil: Date? = nil,
        kind: SyncPendingOperationKind = .updateLocationSharingPreference,
        sequence: Int64 = 1
    ) -> PendingSyncOperationRequest {
        let choice = LocationSharingOperationPayload(
            coupleID: couple ?? self.couple, isEnabled: enabled, consentVersion: consent, source: .settingsToggle,
            pausedUntil: pausedUntil
        )
        return PendingSyncOperationRequest(
            ownerUserID: owner ?? self.owner,
            operation: SyncClientOperation(clientID: UUID(), clientSequence: sequence, localCreatedAt: .distantPast),
            operationKind: kind, idempotencyScope: "location", requestData: try? JSONEncoder().encode(choice),
            coupleID: choice.coupleID
        )
    }

    func response(
        owner: UUID? = nil, couple: UUID? = nil, enabled: Bool = false
    ) -> LocationSharingPreferenceUpdateResponse {
        LocationSharingPreferenceUpdateResponse(
            coupleID: couple ?? self.couple, userID: owner ?? self.owner, isEnabled: enabled,
            enabledAt: nil, disabledAt: Date(), updatedAt: Date()
        )
    }

    func rejectedEndpoint(
        lookup: @escaping @Sendable () async throws -> UUID? = {
            Issue.record("Unexpected server lookup while locked")
            return nil
        }
    ) -> LockedLocationWithdrawal.Endpoint {
        LockedLocationWithdrawal.Endpoint(
            currentCouple: lookup, submit: { _, _, _ in
                Issue.record("Unexpected mutation while locked")
                return nil
            }
        )
    }

    func run(
        _ endpoint: LockedLocationWithdrawal.Endpoint,
        current: @MainActor @Sendable () async -> Bool = { true }
    ) async {
        await drain.run(
            session: SyncSession(userID: owner, relationshipCoupleID: couple),
            store: store, endpoint: endpoint, isCurrent: current
        )
    }

    func pending() async throws -> [PendingSyncOperationSnapshot] {
        try await store.inFlightOperations(ownerUserID: owner, kind: .updateLocationSharingPreference)
    }
}
