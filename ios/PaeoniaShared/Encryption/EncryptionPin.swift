import Foundation

/// A local or synchronized pin wins over the directory. Restoring a server
/// snapshot cannot make an old relationship key current on this installation.
package nonisolated struct EncryptionPin: Codable, Equatable, Sendable {
    package let user: UUID
    package let generation: Int
    package let accountHash: String
    package let couple: UUID?
    let partnerHash: String?
    package let epoch: UUID?
    let epochNumber: Int
    let epochHash: String?
    package var ended: Bool

    package init(owner: EncryptionAccount, pair: VerifiedPair? = nil, ended: Bool = false) {
        user = owner.userID
        generation = owner.generation
        accountHash = owner.transcript.transcriptHash
        couple = pair?.coupleID
        partnerHash = pair?.peer.transcript.transcriptHash
        epoch = pair?.active?.id
        epochNumber = pair?.active?.generation ?? 0
        epochHash = pair?.active?.transcript.transcriptHash
        self.ended = ended
    }

    func checkOwner(_ record: EncryptionAccount) throws {
        guard record.userID == user, record.generation == generation,
              record.transcript.transcriptHash == accountHash else {
            throw ContentProtectionError.revoked
        }
    }

    func checkPair(_ pair: VerifiedPair) throws {
        try checkOwner(pair.own)
        guard !ended, pair.coupleID == couple, pair.peer.transcript.transcriptHash == partnerHash,
              let active = pair.active, active.id == epoch, active.generation == epochNumber,
              active.transcript.transcriptHash == epochHash else { throw ContentProtectionError.revoked }
    }

    func checkSuccessor(_ pair: VerifiedPair) throws {
        try checkOwner(pair.own)
        guard pair.coupleID == couple, epoch != nil else { return }
        guard pair.epochs.count >= epochNumber, epochNumber > 0,
              pair.epochs[epochNumber - 1].transcript.transcriptHash == epochHash,
              (pair.active?.generation ?? pair.next) > epochNumber else {
            throw ContentProtectionError.revoked
        }
    }
}
