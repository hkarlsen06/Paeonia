import Foundation
import SwiftData
import Testing
@testable import PaeoniaApp

struct PendingSyncSessionTests {
    @Test @MainActor func restoredPreferencesCannotDuplicateTheInstallationID() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let oldID = UUID()
        defaults.set(oldID.uuidString, forKey: "paeonia.sync.clientID")
        defaults.set(22, forKey: "paeonia.sync.clientSequence")
        let directory = URL.temporaryDirectory.appending(path: suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        func factory(at path: String) -> SyncClientOperationFactory {
            SyncClientOperationFactory(defaults: defaults) {
                try EncryptionKeychain.installationID(at: directory.appending(path: path))
            }
        }

        let first = factory(at: "original").makeOperation()
        let relaunched = factory(at: "original").makeOperation()
        let migrated = factory(at: "replacement").makeOperation()
        let locked = SyncClientOperationFactory(defaults: defaults) { throw ContentProtectionError.locked }
        #expect(first.clientID == relaunched.clientID)
        #expect(first.clientSequence == 23)
        #expect(relaunched.clientSequence == 24)
        #expect(migrated.clientID != first.clientID)
        #expect(![first.clientID, migrated.clientID, locked.makeOperation().clientID].contains(oldID))
        #expect(factory(at: "original").makeOperation().clientID == first.clientID)
    }

    @Test func queuedScopeSurvivesRelaunchAndKeepsThePayload() async throws {
        let pair = EncryptionFixture.Pair()
        let identity = pair.session(for: pair.alice).identity
        let local = try PaeoniaLocalStore(inMemory: true)
        let original = SwiftDataPendingSyncOperationRepository(container: local.container)
        let request = PaeoniaEncryption.$pendingIdentity.withValue(identity) {
            PendingSyncOperationRequest(
                ownerUserID: pair.alice.id,
                operation: SyncClientOperation(clientID: UUID(), clientSequence: 4),
                operationKind: .storyChainAddLine,
                idempotencyScope: "story-chain:line/scope",
                requestData: Data(#"{"body":"Synthetic continuation"}"#.utf8)
            )
        }
        try await original.enqueue(request)
        let reopened = SwiftDataPendingSyncOperationRepository(container: local.container)
        let rows = try await reopened.readyOperations(ownerUserID: pair.alice.id, limit: 1, now: Date())
        let row = try #require(rows.first)
        #expect(row.coupleID == pair.couple)
        #expect(row.requestData == request.requestData)
        #expect(row.idempotencyScope == request.idempotencyScope)
        #expect(row.operation == request.operation)
    }

    @Test func oldTopicAnswersNeedTheirOriginalCouplesDeterministicInstance() async throws {
        let pair = EncryptionFixture.Pair()
        let question = UUID()
        let store = InMemoryPendingSyncOperationRepository()
        let session = SyncSession(userID: pair.alice.id, activeCoupleID: pair.couple)
        let access = PendingSyncAccess { pair.session(for: pair.alice).identity }
        for couple in [pair.couple, UUID()] {
            let answer = DailySubmitAnswerOperationPayload(
                instanceID: TopicInstanceID.make(coupleID: couple, questionID: question),
                answerID: UUID(), content: .text("Synthetic topic answer"), topicQuestionID: question
            )
            try await store.enqueue(PendingSyncOperationRequest(
                ownerUserID: pair.alice.id, operation: SyncClientOperation(clientID: UUID(), clientSequence: 1),
                operationKind: .submitDailyAnswer, idempotencyScope: "topic",
                requestData: try JSONEncoder().encode(answer)
            ))
        }
        let pending = try await store.readyOperations(ownerUserID: pair.alice.id, limit: 2, now: Date())
        #expect(pending.count == 2)
        #expect(pending.compactMap { try? access.authorize($0, in: session) }.count == 1)
    }

    @Test func lockedEnqueueUsesOnlyTheOwnersSnapshotAndNeverBackfillsOldRows() async throws {
        let local = try PaeoniaLocalStore(inMemory: true)
        let owner = UUID()
        let couple = UUID()
        let store = SwiftDataPendingSyncOperationRepository(container: local.container)
        func enqueue(_ sequence: Int64) async throws {
            try await store.enqueue(PendingSyncOperationRequest(
                ownerUserID: owner, operation: SyncClientOperation(clientID: UUID(), clientSequence: sequence),
                operationKind: .storyChainAddLine, idempotencyScope: "story-chain", requestData: Data("{}".utf8)
            ))
        }
        let context = ModelContext(local.container)
        func save(_ user: UUID, _ relationship: UUID) throws {
            let data = try JSONSerialization.data(withJSONObject: [
                "couple_id": relationship.uuidString, "relationship_status": "active",
                "member_status": "active", "accepted_invite": false
            ])
            context.insert(LocalAccessSyncSnapshot(ownerUserID: user, relationshipStateData: data))
            try context.save()
        }
        try save(UUID(), UUID())
        try await enqueue(1)
        try save(owner, couple)
        try await enqueue(2)
        let rows = try await store.readyOperations(ownerUserID: owner, limit: 2, now: Date())
        #expect(rows.first { $0.operation.clientSequence == 1 }?.coupleID == nil)
        #expect(rows.first { $0.operation.clientSequence == 2 }?.coupleID == couple)
    }

    @Test func aRequestBuiltBeforePrivacyPurgeCannotBeInsertedAfterwards() async throws {
        let owner = UUID()
        let request = PendingSyncOperationRequest(
            ownerUserID: owner,
            operation: SyncClientOperation(clientID: UUID(), clientSequence: 1),
            operationKind: .storyChainAddLine, idempotencyScope: "story-chain"
        )
        LocalPrivacyWriteGuard.shared.invalidate(ownerUserID: owner)
        let store = InMemoryPendingSyncOperationRepository()
        await #expect(throws: LocalPrivacyWriteGuard.WriteError.self) { try await store.enqueue(request) }
        #expect(try await store.readyOperations(ownerUserID: owner, limit: 1, now: Date()).isEmpty)
    }

    @Test func onlyTheOriginalAccountsExplicitLocationWithdrawalCanSendWhileLocked() async throws {
        let owner = UUID()
        let couple = UUID()
        let store = InMemoryPendingSyncOperationRepository()
        let session = SyncSession(userID: owner, relationshipCoupleID: couple)
        let handler = LocationHandler()
        let stream = PendingSyncOperationDrainStream(
            handlers: [handler], access: PendingSyncAccess { throw ContentProtectionError.locked }
        )
        func enqueue(_ enabled: Bool, for id: UUID, consent: String? = nil) async throws -> UUID {
            let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1)
            let payload = LocationSharingOperationPayload(
                coupleID: id, isEnabled: enabled, consentVersion: consent, source: .settingsToggle
            )
            try await store.enqueue(PendingSyncOperationRequest(
                ownerUserID: owner, operation: operation, operationKind: .updateLocationSharingPreference,
                idempotencyScope: "location", requestData: try JSONEncoder().encode(payload), coupleID: couple
            ))
            return operation.id
        }
        _ = try await enqueue(true, for: couple, consent: "v3")
        _ = try await enqueue(false, for: UUID())
        _ = try await enqueue(false, for: couple, consent: "Synthetic user content")
        let disable = try await enqueue(false, for: couple)
        try await stream.push(context: SyncContext(session: session, reason: .startup, pendingOperationStore: store))

        #expect(await handler.sent == [disable])
        let waiting = try await store.inFlightOperations(ownerUserID: owner, kind: .updateLocationSharingPreference)
        #expect(waiting.count == 3)
        #expect(waiting.allSatisfy { $0.attemptCount == 0 })
    }
}

private actor LocationHandler: PendingSyncOperationHandling {
    nonisolated let operationKind = SyncPendingOperationKind.updateLocationSharingPreference
    private(set) var sent: [UUID] = []

    func send(
        _ operation: PendingSyncOperationSnapshot, context _: SyncContext
    ) throws -> PendingSyncOperationSendResult {
        sent.append(operation.operation.id)
        let payload = try JSONDecoder().decode(
            LocationSharingOperationPayload.self, from: #require(operation.requestData)
        )
        let body = UpdateLocationSharingPreferenceRequest(payload: payload, operation: operation.operation)
        let write = LocationWrite(body, ownerID: operation.ownerUserID, coupleID: payload.coupleID)
        let data = try JSONEncoder().encode(write)
        var row = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        try LocationProtection.protect(
            path: "location:update_location_sharing_preference", arguments: &row, encryption: PaeoniaEncryption()
        )
        #expect(row["p_expected_owner_id"] as? String == operation.ownerUserID.encryptionID)
        #expect(row["p_expected_couple_id"] == nil)
        #expect((row["p_couple_id"] as? String)?.lowercased() == payload.coupleID.encryptionID)
        #expect(row["p_is_enabled"] as? Bool == false)
        #expect(row["p_approval"] == nil)
        return .succeeded
    }
}
