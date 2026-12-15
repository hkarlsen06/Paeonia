import Foundation

/// In the private, sealed progress record only. A reserve may have reached
/// the server even if its reply and the reservation context did not.
nonisolated struct WidgetUploadOwner: Codable, Equatable, Sendable {
    let userID: UUID
    let deviceID: UUID?
    let coupleID: UUID?
    let epochID: UUID?

    /// The welcome flow knows the authenticated user before key setup.
    /// Bind the approved installation before attempting any upload.
    init(welcomeUserID: UUID) {
        userID = welcomeUserID
        deviceID = nil
        coupleID = nil
        epochID = nil
    }

    init(_ identity: EncryptionIdentity) {
        userID = identity.userID
        deviceID = identity.deviceID
        coupleID = identity.coupleID
        epochID = identity.epochID
    }

    init(_ context: MediaUploadContext) {
        userID = context.item.ownerUserID
        deviceID = context.deviceID
        coupleID = context.coupleID
        epochID = context.epochID
    }
}

nonisolated extension WidgetPendingUploadSnapshot {
    func source(for identity: EncryptionIdentity, personal: Bool) throws -> WidgetUploadOwner {
        guard (identity.coupleID == nil) == personal, (identity.epochID == nil) == personal else {
            throw ContentProtectionError.revoked
        }
        let current = WidgetUploadOwner(identity)
        let receipt = progress?.reservation?.context.map(WidgetUploadOwner.init)
        guard let saved = uploadOwner ?? receipt else { throw ContentProtectionError.revoked }
        guard saved.userID == identity.userID, receipt == nil || receipt?.userID == identity.userID else {
            throw ContentProtectionError.wrongContext
        }
        if isFirstDay {
            let welcome = saved.deviceID == nil && progress == nil
            guard saved.coupleID == nil, saved.epochID == nil, welcome || saved.deviceID == identity.deviceID,
                  receipt == nil || receipt == saved else { throw ContentProtectionError.revoked }
            return current
        }
        guard !personal, saved.coupleID == identity.coupleID, saved.epochID != nil,
              saved.epochID != identity.epochID || saved.deviceID == identity.deviceID else {
            throw ContentProtectionError.revoked
        }
        if let receipt, progress?.personal == false, receipt.coupleID != saved.coupleID {
            throw ContentProtectionError.revoked
        }
        return saved
    }
}
