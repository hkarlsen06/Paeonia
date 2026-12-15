import Foundation

nonisolated extension MediaUploadContext {
    /// The durable reservation still identifies the same asset. A separate
    /// current signature authorizes retiring just the old, unlinked upload.
    func rotationProof(using encryption: PaeoniaEncryption) throws -> String? {
        guard let previous = PaeoniaEncryption.retryEpoch, coupleID != nil else { return nil }
        try validate(using: encryption)
        guard previous != epochID, try encryption.requireIdentity() == PaeoniaEncryption.pendingIdentity else {
            throw ContentProtectionError.revoked
        }
        let intent = item.reservation(audience: audience)
        let proof = ContentBinding(
            "media_rotate_\(item.purpose)", object: intent.object,
            revision: "\(intent.revision):\(previous.encryptionID)", audience: audience
        )
        return try encryption.sealEphemeral(Data([1]), for: proof)
    }

    /// Reissuing an intent and making its network request are separate
    /// steps. If the app quit between them, ask for the receipt again.
    func reservationError(_ error: PaeoniaConvexError, using encryption: PaeoniaEncryption) throws -> any Error {
        let prefix = "media upload requires rotation from "
        guard case let .server(PaeoniaConvexError.accessDeniedCode, message) = error, message.hasPrefix(prefix),
              let previous = UUID(uuidString: String(message.dropFirst(prefix.count))),
              previous != epochID, coupleID != nil,
              try encryption.requireIdentity() == PaeoniaEncryption.pendingIdentity else { return error }
        try validate(using: encryption)
        return RotationRequired(previousEpoch: previous)
    }

    /// Call after authenticating every saved segment against the original input.
    func needsFreshFile(_ reference: EncryptedMediaReference, using encryption: PaeoniaEncryption) throws -> Bool {
        let header = try encryption.inspect(reference.encryptedDescriptor)
        guard reference.item == item, header.author == item.ownerUserID, header.couple == coupleID,
              header.binding.audience == audience else { throw ContentProtectionError.wrongContext }
        if header.epoch == epochID {
            guard header.device == deviceID else {
                try validate(using: encryption)
                if try encryption.requireIdentity() == PaeoniaEncryption.pendingIdentity { throw DeliveryUnconfirmed() }
                throw ContentProtectionError.revoked
            }
            return false
        }
        guard let previous = header.epoch, coupleID != nil,
              try encryption.requireIdentity() == PaeoniaEncryption.pendingIdentity else {
            throw ContentProtectionError.revoked
        }
        guard PaeoniaEncryption.retryAfterRotation else { throw RotationRequired(previousEpoch: previous) }
        guard PaeoniaEncryption.retryEpoch == previous else { throw ContentProtectionError.revoked }
        return true
    }
}
