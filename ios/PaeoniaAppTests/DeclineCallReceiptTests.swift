import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct DeclineCallReceiptTests {
    private let owner = UUID()
    private let couple = UUID()
    private let call = UUID()
    private let thread = UUID()
    private let previous = UUID()
    private let operation = SyncClientOperation(clientID: UUID(), clientSequence: 37)
    private let cache = InMemoryThreadChatCache()
    private let store = InMemoryPendingSyncOperationRepository()
    private var payload: DeclineCallReplyPayload {
        DeclineCallReplyPayload(callID: call, coupleID: couple, body: "In a meeting")
    }
    private var context: SyncContext {
        SyncContext(session: .init(userID: owner, activeCoupleID: couple), reason: .localChange,
                    pendingOperationStore: store)
    }
    private var identity: EncryptionIdentity {
        EncryptionIdentity(userID: owner, deviceID: UUID(), coupleID: couple, partnerID: UUID(), epochID: UUID())
    }
    private var accepted: OperationAcknowledgment {
        OperationAcknowledgment(
            committed: true, threadID: thread, messageID: operation.id, callID: call, mediaAssetIDs: []
        )
    }

    private func pending(_ other: SyncClientOperation? = nil) async throws -> PendingSyncOperationSnapshot {
        let operation = other ?? operation
        let data = try JSONEncoder().encode(payload)
        try await store.enqueue(PendingSyncOperationRequest(
            ownerUserID: owner, operation: operation, operationKind: .declineCallWithReply,
            idempotencyScope: "thread-chat", requestData: data, coupleID: couple
        ))
        try await store.markSending(clientOperationID: operation.id, at: .now)
        var pending = chatPendingSnapshot(ownerUserID: owner, operation: operation,
                                          kind: .declineCallWithReply, payload: data)
        pending.coupleID = couple
        return pending
    }

    private func rows() async -> [ThreadChatMessage] {
        await cache.messages(ownerUserID: owner, subjectID: ThreadChatSubject.couple.id)
    }

    private func retry(
        _ queued: PendingSyncOperationSnapshot, via endpoint: RotatingCallEndpoint,
        receipt: OperationAcknowledgment?
    ) async throws -> PendingSyncOperationSendResult {
        let active = identity
        let handler = DeclineCallReplyOperationHandler(backend: endpoint, cache: cache)
        let lookup: OperationReceiptLookup = { [operation, previous] input, kind, prior in
            guard operation == input, prior == previous, kind == "decline_call_with_reply" else {
                throw ContentProtectionError.wrongContext
            }
            guard let receipt else { throw ContentProtectionError.expired }
            return receipt
        }
        return try await PaeoniaEncryption.$pendingIdentity.withValue(active) {
            try await handler.sendRecoveringRotation(
                queued, context: context, access: PendingSyncAccess { active }, lookup: lookup
            )
        }
    }

    @Test func signedReplyRequestPreservesTheOriginalClientOperation() throws {
        let request = DeclineCallReplyRequest(callID: call, reply: payload.body, operation: operation)
        let encoder = PaeoniaConvexClient.encoder
        let actual = try JSONSerialization.jsonObject(with: encoder.encode(request))
        let original = try JSONSerialization.jsonObject(with: encoder.encode(ClientOperationFields(operation)))
        var fields = try #require(actual as? [String: Any])
        #expect(fields.removeValue(forKey: "p_call_id") as? String == call.uuidString)
        #expect(fields.removeValue(forKey: "p_reply") as? String == payload.body)
        #expect(NSDictionary(dictionary: fields).isEqual(original))
    }

    @Test func rotatedDeliveryUsesTheReceiptWithoutASecondDecline() async throws {
        let queued = try await pending()
        let endpoint = RotatingCallEndpoint(previous, thread)
        let response = try JSONSerialization.data(withJSONObject: [
            "committed": true, "call_id": call.uuidString, "thread_id": thread.uuidString,
            "message_id": operation.id.uuidString, "media_asset_ids": []
        ])
        let confirmed = try JSONDecoder().decode(OperationAcknowledgment.self, from: response)
        #expect(try await retry(queued, via: endpoint, receipt: confirmed) == .succeeded)
        #expect(await endpoint.operations == [operation])
        let reply = try #require(await rows().first)
        #expect(reply.threadID == thread)
        #expect(reply.delivery == .sent)
        #expect(reply.body == payload.body)
        #expect(reply.replyTo == .message(call))
    }

    @Test func onlyAConfirmedAbsencePermitsOneRetryWithTheSameOperation() async throws {
        let queued = try await pending()
        let endpoint = RotatingCallEndpoint(previous, thread)
        let result = try await retry(queued, via: endpoint, receipt: .init(committed: false))
        #expect(result == .succeeded)
        #expect(await endpoint.operations == [operation, operation])
        #expect(await rows().map(\.delivery) == [.sent])
    }

    /// The answer was lost, and then the subscription was out until the reply was too old to go by itself.
    @Test(arguments: [true, false]) func anOldReplyAsksBeforeItIsCalledUnsent(didArrive: Bool) async throws {
        let old = SyncClientOperation(
            clientID: UUID(), clientSequence: 38, localCreatedAt: Date(timeIntervalSinceNow: -25 * 60 * 60)
        )
        var queued = try await pending(old)
        (queued.waitedForSubscription, queued.lastFailureKind) = (true, .interrupted)
        await cache.append(payload.sendingCopy(operation: old, senderUserID: owner), ownerUserID: owner)
        let receipt = didArrive ? OperationAcknowledgment(
            committed: true, threadID: thread, messageID: old.id, callID: call, mediaAssetIDs: []
        ) : OperationAcknowledgment(committed: false)
        let (endpoint, active) = (RotatingCallEndpoint(previous, thread), identity)
        _ = try await PaeoniaEncryption.$pendingIdentity.withValue(active) {
            try await DeclineCallReplyOperationHandler(backend: endpoint, cache: cache).sendRecoveringRotation(
                queued, context: context, access: PendingSyncAccess { active }, lookup: { _, _, _ in receipt }
            )
        }
        #expect(await endpoint.operations.isEmpty)
        #expect(await rows().map(\.delivery) == [didArrive ? .sent : .failed])
    }

    @Test func unknownDeliveryRetainsTheOriginalReplyForReview() async throws {
        let queued = try await pending()
        let endpoint = RotatingCallEndpoint(previous, thread)
        await #expect(throws: DeliveryUnconfirmed.self) { try await retry(queued, via: endpoint, receipt: nil) }
        let handled = await PaeoniaEncryption.$pendingIdentity.withValue(identity) {
            await DeclineCallReplyOperationHandler(cache: cache).recoverUnconfirmed(queued, context: context)
        }
        #expect(handled)
        #expect(await endpoint.operations == [operation])
        let reply = try #require(await rows().first)
        #expect(reply.delivery == .failed)
        #expect(reply.body == payload.body)
        #expect(reply.replyTo == .message(call))
    }

    @Test func previousTextStaysGoneAndLiveEditsSurvive() async throws {
        let queued = try await pending()
        let handler = DeclineCallReplyOperationHandler(cache: cache)
        let unavailable = OperationAcknowledgment(committed: true, unavailable: true, callID: call)
        await cache.append(payload.sendingCopy(operation: operation, senderUserID: owner), ownerUserID: owner)
        #expect(try await handler.reconcile(unavailable, for: queued, context: context) == .succeeded)
        #expect(await rows().isEmpty)
        let edited = ThreadChatMessage(
            id: operation.id, threadID: thread, subjectID: ThreadChatSubject.couple.id, senderUserID: owner,
            body: "Updated", createdAt: .now, clientOperationID: operation.id, delivery: .sent,
            replyTo: .message(call), editedAt: .now, bodyRevision: UUID()
        )
        await cache.saveMessages([edited], ownerUserID: owner, subjectID: edited.subjectID)
        #expect(try await handler.reconcile(accepted, for: queued, context: context) == .succeeded)
        #expect(try await handler.reconcile(unavailable, for: queued, context: context) == .succeeded)
        #expect(await rows() == [edited])
    }

    @Test func aCommittedDeclineAloneDoesNotCountAsASentReply() async throws {
        let queued = try await pending()
        let endpoint = RotatingCallEndpoint(previous, thread)
        let refused = OperationAcknowledgment(committed: true, threadID: thread, callID: call)
        let result = try await retry(queued, via: endpoint, receipt: refused)
        guard case .terminalFailure = result else {
            Issue.record("The decline was accepted but the reply was refused")
            return
        }
        #expect(await endpoint.operations == [operation])
        let reply = try #require(await rows().first)
        #expect(reply.delivery == .failed)
        #expect(reply.body == payload.body)
        #expect(reply.replyTo == .message(call))
    }

    @Test func wrongCallOrMessageCannotConfirmTheLocalReply() async throws {
        let queued = try await pending()
        let handler = DeclineCallReplyOperationHandler(cache: cache)
        let sending = payload.sendingCopy(operation: operation, senderUserID: owner)
        await cache.append(sending, ownerUserID: owner)
        var other = accepted
        other.callID = UUID()
        var missing = accepted
        missing.callID = nil
        var replaced = accepted
        replaced.messageID = UUID()
        var unexpected = accepted
        unexpected.mediaAssetIDs = [UUID()]
        for invalid in [other, missing, replaced, unexpected] {
            await #expect(throws: ContentProtectionError.staleRevision) {
                try await handler.reconcile(invalid, for: queued, context: context)
            }
        }
        #expect(await rows() == [sending])
    }

    @Test(arguments: [true, false])
    func aPendingTakeBackKeepsOnlyTheConfirmedIDForDeletion(byMessageID: Bool) async throws {
        let queued = try await pending()
        let deletion = DeleteChatMessagePayload(
            subjectID: ThreadChatSubject.couple.id,
            target: byMessageID ? .message(operation.id) : .sentBy(operationID: operation.id)
        )
        try await store.enqueue(PendingSyncOperationRequest(
            ownerUserID: owner, operation: SyncClientOperation(clientID: operation.clientID, clientSequence: 38),
            operationKind: .deleteThreadMessage, idempotencyScope: "delete",
            requestData: try JSONEncoder().encode(deletion), coupleID: couple
        ))
        let endpoint = RotatingCallEndpoint(previous, thread)
        #expect(try await retry(queued, via: endpoint, receipt: accepted) == .succeeded)
        let reply = try #require(await rows().first)
        #expect(reply.clientOperationID == operation.id)
        #expect(reply.body.isEmpty)
        #expect(reply.isDeleted)
    }
}

private actor RotatingCallEndpoint: CallReplyDeclining {
    let previous: UUID
    let thread: UUID
    private(set) var operations: [SyncClientOperation] = []

    init(_ previous: UUID, _ thread: UUID) {
        self.previous = previous
        self.thread = thread
    }

    func declineCall(callID _: UUID, reply _: String, operation: SyncClientOperation) throws -> DeclinedCallReply {
        operations.append(operation)
        guard PaeoniaEncryption.retryEpoch == previous else { throw RotationRequired(previousEpoch: previous) }
        return DeclinedCallReply(replyMessageID: operation.id, threadID: thread)
    }
}
