import Foundation

nonisolated struct OperationAcknowledgment: Decodable, Sendable {
    let committed: Bool
    var unavailable: Bool?
    var threadID: UUID?
    var messageID: UUID?
    var callID: UUID?
    var memoryID: UUID?
    var mediaAssetIDs: [UUID]?

    enum CodingKeys: String, CodingKey {
        case committed, unavailable
        case threadID = "thread_id"
        case messageID = "message_id"
        case callID = "call_id"
        case memoryID = "memory_id"
        case mediaAssetIDs = "media_asset_ids"
    }
}

typealias OperationReceiptLookup = @Sendable (SyncClientOperation, String, UUID) async throws -> OperationAcknowledgment

nonisolated extension SyncClientOperation {
    /// Half of the margin before the server's receipt expires.
    var isFutureDated: Bool { localCreatedAt.timeIntervalSinceNow > 12 * 3_600 }

    /// The ledger expires after 30 server days. A timestamp beyond
    /// the permitted skew cannot establish that a replay is safe.
    var outsideReceiptWindow: Bool { isFutureDated || Date.now.timeIntervalSince(localCreatedAt) >= 29 * 86_400 }
}

nonisolated extension PaeoniaConvexClient {
    /// This can confirm a specific previous send. It never reads the saved
    /// response, whose contents or permissions may have changed since then.
    func wasCommitted(_ operation: SyncClientOperation, kind: String, previousEpoch: UUID) async throws -> Bool {
        try await acknowledgment(operation, kind, previousEpoch).committed
    }

    func acknowledgment(
        _ operation: SyncClientOperation, _ kind: String, _ previousEpoch: UUID
    ) async throws -> OperationAcknowledgment {
        let identity = try encryption.requireIdentity()
        guard let coupleID = identity.coupleID, identity.epochID != nil,
              PaeoniaEncryption.pendingIdentity == identity else { throw ContentProtectionError.revoked }
        let query = try OperationReceipt(
            operation, kind: kind, previous: previousEpoch, owner: identity.userID,
            couple: coupleID, encryption: encryption
        )
        let found: OperationAcknowledgment = try await self.query("operationReceipts:was_committed", args: query)
        try Task.checkCancellation()
        guard try encryption.requireIdentity() == identity else { throw ContentProtectionError.revoked }
        // The ledger expires after 30 days. A missing record beyond that
        // window cannot prove that it is safe to replay a mutable edit.
        if !found.committed, operation.outsideReceiptWindow { throw ContentProtectionError.expired }
        return found
    }
}

nonisolated struct OperationReceipt: Encodable {
    let clientOperationID: String
    let clientID: String
    let clientSequence: Int64
    let operationKind: String
    let coupleID: String
    let previousEpochID: String
    let proof: String

    enum CodingKeys: String, CodingKey {
        case clientOperationID = "client_operation_id"
        case clientID = "client_id"
        case clientSequence = "client_sequence"
        case operationKind = "operation_kind"
        case coupleID = "couple_id"
        case previousEpochID = "previous_epoch_id"
        case proof
    }

    init(
        _ operation: SyncClientOperation, kind: String, previous: UUID, owner: UUID,
        couple: UUID, encryption: PaeoniaEncryption
    ) throws {
        clientOperationID = operation.id.encryptionID
        clientID = operation.clientID.encryptionID
        clientSequence = operation.clientSequence
        operationKind = kind
        coupleID = couple.encryptionID
        previousEpochID = previous.encryptionID
        let revision = [
            "receipt1", owner.encryptionID, coupleID, clientOperationID, clientID, String(clientSequence),
            kind, previousEpochID
        ].joined(separator: "\n").transcriptHash
        proof = try encryption.sealEphemeral(
            Data(), for: ContentBinding("operation_receipt", object: clientOperationID, revision: revision)
        )
    }
}
