import CryptoKit
import Foundation

nonisolated struct SyncClientOperation: Codable, Equatable, Sendable {
    let id: UUID
    let clientID: UUID
    let clientSequence: Int64
    let localCreatedAt: Date

    init(
        id: UUID = UUID(),
        clientID: UUID,
        clientSequence: Int64,
        localCreatedAt: Date = Date()
    ) {
        self.id = id
        self.clientID = clientID
        self.clientSequence = clientSequence
        self.localCreatedAt = localCreatedAt
    }
}

/// The four fields every client operation write sends.
nonisolated struct ClientOperationFields: Encodable {
    let clientOperationID: UUID
    let clientID: UUID
    let clientSequence: Int64
    let localCreatedAt: Date

    init(_ operation: SyncClientOperation) {
        clientOperationID = operation.id
        clientID = operation.clientID
        clientSequence = operation.clientSequence
        localCreatedAt = operation.localCreatedAt
    }

    enum CodingKeys: String, CodingKey {
        case clientOperationID = "p_client_operation_id"
        case clientID = "p_client_id"
        case clientSequence = "p_client_sequence"
        case localCreatedAt = "p_local_created_at"
    }
}

protocol SyncClientOperationProviding: AnyObject {
    func makeOperation() -> SyncClientOperation
}

final class SyncClientOperationFactory: SyncClientOperationProviding {
    static let shared = SyncClientOperationFactory()

    private static let sequenceKey = "paeonia.sync.clientSequence"

    private let defaults: UserDefaults
    private let clientID: UUID

    init(
        defaults: UserDefaults = .standard,
        installationID: () throws -> UUID = { try EncryptionKeychain.installationID() }
    ) {
        self.defaults = defaults
        // Preferences migrate to a replacement phone. The installation marker
        // does not. Never expose the marker itself or reuse the backed-up ID if
        // device storage is temporarily unavailable.
        let installation = (try? installationID()) ?? UUID()
        let digest = SHA256.hash(data: Data(("paeonia.sync.client.v1." + installation.uuidString).utf8))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x80
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        clientID = bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }

    func makeOperation() -> SyncClientOperation {
        let current = (defaults.object(forKey: Self.sequenceKey) as? NSNumber)?.int64Value ?? 0
        let sequence = current >= 0 && current < Int64.max ? current + 1 : 1
        defaults.set(sequence, forKey: Self.sequenceKey)
        return SyncClientOperation(clientID: clientID, clientSequence: sequence)
    }
}
