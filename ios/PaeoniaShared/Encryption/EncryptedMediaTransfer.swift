import Foundation

/// Only the owner device can turn a private upload into a paired one. The same
/// grant is safe to resend after a timeout or when the inviter comes back online.
nonisolated extension PaeoniaConvexClient {
    package func rewrapPrePairMedia() async throws {
        let identity = try encryption.requireIdentity()
        guard let scope = MediaTransferScope(identity) else { return }
        try await PaeoniaEncryption.$pendingIdentity.withValue(identity) {
            try await shareListedMedia(scope: scope, identity: identity)
        }
    }

    private func shareListedMedia(scope: MediaTransferScope, identity: EncryptionIdentity) async throws {
        var cursor: String?
        var visited = Set<String>()
        var missingKey = false
        // A failed photo must not hold back the first drawing. The caller asks again later.
        var failure: (any Error)?
        repeat {
            try Task.checkCancellation()
            guard try encryption.requireIdentity() == identity else { throw ContentProtectionError.revoked }
            let page: MediaTransferPage = try await query(
                "media:list_pre_pair_media", args: MediaTransferList(scope: scope, cursor: cursor)
            )
            guard page.items.count <= 25 else { throw ContentProtectionError.malformed }
            for item in page.items {
                try Task.checkCancellation()
                guard let grant = try item.grant(scope: scope, encryption: encryption) else {
                    // An inaccessible profile photo must not prevent a later drawing from arriving.
                    missingKey = true
                    continue
                }
                try Task.checkCancellation()
                guard try encryption.requireIdentity() == identity else { throw ContentProtectionError.revoked }
                failure = try await share(grant) ?? failure
            }
            cursor = page.cursor
            if let cursor, !visited.insert(cursor).inserted { throw ContentProtectionError.malformed }
        } while cursor != nil
        // The caller does not ask again for a key this phone lost, so another failure comes first.
        let lostKey: (any Error)? = missingKey ? ContentProtectionError.missingKey : nil
        if let failure = failure ?? lostKey { throw failure }
    }

    /// Sends one grant. Returns a failure the listing can step past.
    private func share(_ grant: MediaTransferGrant) async throws -> (any Error)? {
        do {
            try await mutation("media:share_pre_pair_media", args: grant)
            return nil
        } catch {
            if error.isCancellation || (error as? ContentProtectionError) == .revoked { throw error }
            return error
        }
    }
}

nonisolated private struct MediaTransferPage: Decodable {
    let items: [Item]
    let cursor: String?

    struct Item: Decodable {
        let media: EncryptedMediaReference
        let bounds: SealedWidgetBounds?

        func grant(scope: MediaTransferScope, encryption: PaeoniaEncryption) throws -> MediaTransferGrant? {
            let item = media.item
            let identity = try encryption.requireIdentity()
            guard item.ownerUserID == identity.userID, identity.coupleID == scope.coupleID,
                  identity.partnerID == scope.partnerID, identity.epochID == scope.epochID else {
                throw ContentProtectionError.wrongContext
            }
            let descriptor: String?
            do {
                descriptor = try EncryptedMedia.transfer(media, encryption: encryption, fromListing: true)
            } catch ContentProtectionError.missingKey {
                // The bounds and description still need independent verification.
                descriptor = nil
            }
            let sharedBounds: SealedWidgetBounds?
            if MediaReadContext(.profile, parentID: identity.userID).accepts(item), bounds == nil {
                sharedBounds = nil
            } else if item.purpose == "widget_drawing_payload", item.mediaType == "drawing_payload", let bounds {
                do {
                    sharedBounds = try bounds.grant(item, encryption: encryption)
                } catch ContentProtectionError.missingKey {
                    return nil
                }
            } else {
                throw ContentProtectionError.wrongContext
            }
            guard let descriptor else { return nil }
            return MediaTransferGrant(scope: scope, mediaID: item.id, descriptor: descriptor, bounds: sharedBounds)
        }
    }
}

nonisolated private struct MediaTransferScope: Encodable {
    let coupleID: UUID
    let partnerID: UUID
    let epochID: UUID

    init?(_ identity: EncryptionIdentity) {
        guard let coupleID = identity.coupleID, let partnerID = identity.partnerID,
              let epochID = identity.epochID else { return nil }
        self.coupleID = coupleID
        self.partnerID = partnerID
        self.epochID = epochID
    }

    enum CodingKeys: String, CodingKey {
        case coupleID = "p_couple_id"
        case partnerID = "p_partner_id"
        case epochID = "p_epoch_id"
    }
}

nonisolated private struct MediaTransferList: Encodable {
    let scope: MediaTransferScope
    let cursor: String?

    enum CodingKeys: String, CodingKey {
        case cursor = "p_cursor"
    }

    func encode(to encoder: any Encoder) throws {
        try scope.encode(to: encoder)
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encodeIfPresent(cursor, forKey: .cursor)
    }
}

nonisolated private struct MediaTransferGrant: Encodable {
    let scope: MediaTransferScope
    let mediaID: UUID
    let descriptor: String
    let bounds: SealedWidgetBounds?

    enum CodingKeys: String, CodingKey {
        case mediaID = "p_media_asset_id"
        case descriptor = "p_shared_descriptor"
        case bounds = "p_bounds"
    }

    func encode(to encoder: any Encoder) throws {
        try scope.encode(to: encoder)
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(mediaID, forKey: .mediaID)
        try fields.encode(descriptor, forKey: .descriptor)
        try fields.encodeIfPresent(bounds, forKey: .bounds)
    }
}
