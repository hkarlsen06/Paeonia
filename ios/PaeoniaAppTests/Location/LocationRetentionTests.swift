import Foundation
import SwiftData
import Testing
@testable import PaeoniaApp

struct LocationRetentionTests {
    private let owner = UUID()
    private let couple = UUID()
    private let bytes = Data("synthetic location".utf8)

    @Test func completedDiscardedAndSupersededFixesLeaveNoPayloadOrHash() async throws {
        let store = try PaeoniaLocalStore(inMemory: true)
        let repository = SwiftDataPendingSyncOperationRepository(container: store.container)
        let succeeded = try await enqueue(in: repository)
        let superseded = try await enqueue(in: repository)
        let pending = try await enqueue(in: repository)
        let other = try await enqueue(.submitDailyAnswer, in: repository)
        try await repository.markSucceeded(clientOperationID: succeeded, at: Date())
        for id in [superseded, other] {
            try await repository.markTerminalFailure(clientOperationID: id, errorDescription: "replaced", at: Date())
        }

        let rows = try ModelContext(store.container).fetch(FetchDescriptor<LocalPendingSyncOperation>())
        #expect(rows.count == 4)
        for row in rows {
            if row.clientOperationID == pending || row.clientOperationID == other {
                #expect(row.requestData == bytes && row.requestHash == bytes)
            } else {
                #expect(row.requestData == nil && row.requestHash == nil)
            }
        }
        try await repository.deleteCompleted(ownerUserID: owner)
        let kept = try ModelContext(store.container).fetch(FetchDescriptor<LocalPendingSyncOperation>())
        #expect(Set(kept.map(\.clientOperationID)) == [pending, other])
    }

    @Test func upgradeCleanupAlsoRemovesOlderTerminalLocationPayloads() async throws {
        let store = try PaeoniaLocalStore(inMemory: true)
        let repository = SwiftDataPendingSyncOperationRepository(container: store.container)
        let context = ModelContext(store.container)
        let existing = LocalPendingSyncOperation(
            ownerUserID: owner, operation: SyncClientOperation(clientID: UUID(), clientSequence: 1),
            operationKind: .updateLatestPartnerLocation, idempotencyScope: "old-location",
            requestHash: bytes, requestData: bytes, status: .failedTerminal
        )
        existing.lastAttemptAt = Date()
        context.insert(existing)
        try context.save()
        try await repository.deleteCompleted(ownerUserID: owner)
        let remaining = try ModelContext(store.container).fetch(FetchDescriptor<LocalPendingSyncOperation>())
        #expect(remaining.isEmpty)
    }

    @Test func restartingAnOldUploadKeepsItsReferenceAndErasesTheOutboxCoordinates() async throws {
        let store = try PaeoniaLocalStore(inMemory: true)
        let repository = SwiftDataPendingSyncOperationRepository(container: store.container)
        let legacy = LatestPartnerLocationOperationPayload(
            coupleID: couple,
            location: LocationPoint(latitude: 62.1234, longitude: 9, capturedAt: Date()),
            source: .manualRefresh
        )
        let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        try await repository.enqueue(PendingSyncOperationRequest(
            ownerUserID: owner, operation: operation, operationKind: .updateLatestPartnerLocation,
            idempotencyScope: operation.id.uuidString, requestHash: bytes, requestData: try JSONEncoder().encode(legacy)
        ))
        try await repository.markSending(clientOperationID: operation.id, at: .now)
        try await repository.resetInFlight(ownerUserID: owner)
        let rows = try await repository.inFlightOperations(ownerUserID: owner, kind: .updateLatestPartnerLocation)
        let queued = try #require(rows.first)
        #expect(queued.status == .retrying && queued.operation.id == operation.id)
        let data = try #require(queued.requestData)
        let fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(fields == ["coupleID": couple.uuidString])
        #expect(queued.requestHash == nil)
    }

    @Test func aLateServerReplyCannotRecreateAPinAfterRevocationOrReplaceANewerOperation() async throws {
        let store = try PaeoniaLocalStore(inMemory: true)
        let repositories: [any OwnLocationSnapshotPersisting] = [
            InMemoryOwnLocationSnapshotRepository(), SwiftDataOwnLocationSnapshotRepository(container: store.container)
        ]
        for repository in repositories {
            let operation = UUID()
            try await repository.save(snapshot(pending: operation, captured: 5))
            try await repository.delete(ownerUserID: owner, coupleID: couple)
            try await confirm(operation, in: repository)
            #expect(try await repository.load(ownerUserID: owner, coupleID: couple) == nil)

            let replacement = snapshot(pending: UUID(), captured: 8)
            try await repository.save(replacement)
            try await confirm(operation, in: repository)
            #expect(try await repository.load(ownerUserID: owner, coupleID: couple) == replacement)
            try await confirm(try #require(replacement.pendingOperationID), in: repository)
            let stored = try await repository.load(ownerUserID: owner, coupleID: couple)
            #expect(stored == snapshot(pending: nil, captured: 9))
        }
    }

    @Test func concurrentBackgroundRepliesKeepOnlyTheLatestAndNeverReplaceANewerPendingPin() async throws {
        let store = try PaeoniaLocalStore(inMemory: true)
        let first = SwiftDataOwnLocationSnapshotRepository(container: store.container)
        let second = SwiftDataOwnLocationSnapshotRepository(container: store.container)
        let older = snapshot(pending: nil, captured: 2)
        let pending = snapshot(pending: UUID(), captured: 3)
        async let background: Void = first.saveIfNewer(older)
        async let foreground: Void = second.save(pending)
        _ = try await (background, foreground)
        try await first.saveIfNewer(older)
        try await first.finishUpload(ownerUserID: owner, coupleID: couple, operationID: UUID(), result: .rejected)
        #expect(try await second.load(ownerUserID: owner, coupleID: couple) == pending)
        let newer = snapshot(pending: nil, captured: 4)
        try await first.saveIfNewer(newer)
        #expect(try await second.load(ownerUserID: owner, coupleID: couple) == newer)
    }

    private func enqueue(
        _ kind: SyncPendingOperationKind = .updateLatestPartnerLocation,
        in repository: SwiftDataPendingSyncOperationRepository
    ) async throws -> UUID {
        let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        try await repository.enqueue(PendingSyncOperationRequest(
            ownerUserID: owner, operation: operation, operationKind: kind,
            idempotencyScope: operation.id.uuidString, requestHash: bytes, requestData: bytes
        ))
        return operation.id
    }

    private func snapshot(pending: UUID?, captured: TimeInterval) -> OwnLocationSnapshot {
        let date = Date(timeIntervalSince1970: captured)
        return OwnLocationSnapshot(
            ownerUserID: owner, coupleID: couple,
            location: LocationPoint(latitude: 59, longitude: 10, capturedAt: date),
            source: .foregroundOpen, pendingOperationID: pending, updatedAt: date
        )
    }

    private func confirm(_ operationID: UUID, in repository: any OwnLocationSnapshotPersisting) async throws {
        try await repository.finishUpload(
            ownerUserID: owner, coupleID: couple, operationID: operationID,
            result: .accepted(snapshot(pending: nil, captured: 9))
        )
    }
}

extension LocationRetentionTests {
    @Test func aPendingPauseOrOptOutClearsThePartnerPinAndBlocksWeatherEvenAfterALateLiveUpdate() async throws {
        let pair = try EncryptionFixture.makePair()
        let identity = try pair.alice.requireIdentity()
        let id = try #require(identity.coupleID)
        let local = try PaeoniaLocalStore(inMemory: true)
        let repositories: [any LocationVisibilitySnapshotPersisting] = [
            InMemoryLocationVisibilityRepository(),
            SwiftDataLocationVisibilityRepository(container: local.container, ledger: PendingSharingChoiceLedger())
        ]
        let point = LocationPoint(latitude: 59.9, longitude: 10.7, capturedAt: .now)
        let remote = LocationVisibilitySnapshot(
            ownerUserID: identity.userID, coupleID: id, viewerUserID: identity.userID,
            partnerUserID: identity.partnerID, visibilityState: .visible, viewerSharingEnabled: true,
            partnerSharingEnabled: true, partnerLocation: point, partnerLocationIsStale: false,
            updatedAt: .now, refreshedAt: .now
        )
        for repository in repositories {
            try await repository.saveRemote(remote, preservingLocalSharingChoiceIf: false)
            #expect(try await repository.localSharingSnapshot(for: identity) != nil)
            #expect(try await repository.allowsPartnerWeather(for: identity))
            #expect(try await !repository.allowsPartnerWeather(for: pair.bob.requireIdentity()))
            for pause in [true, false] {
                try await repository.setViewerSharingEnabled(
                    ownerUserID: identity.userID, coupleID: id, isEnabled: pause,
                    pausedUntil: pause ? Date().addingTimeInterval(600) : nil, updatedAt: .now
                )
                #expect(try await repository.load(ownerUserID: identity.userID, coupleID: id)?.partnerLocation == nil)
                try await repository.saveRemote(remote, preservingLocalSharingChoiceIf: true)
                #expect(try await repository.localSharingSnapshot(for: identity) == nil)
                #expect(try await !repository.allowsPartnerWeather(for: identity))
                #expect(try await repository.load(ownerUserID: identity.userID, coupleID: id)?.partnerLocation == nil)
            }
        }
    }
}
