import CryptoKit
import Foundation

/// Facts the screen already knows, independently of the signed URL response.
/// Some summary rows have an asset ID and purpose only. A more specific request
/// never uses the result of a less specific request, even from the local cache.
package nonisolated struct MediaReadContext: Codable, Hashable, Sendable {
    package enum Purpose: String, Codable, Sendable {
        case memory = "memory_photo"
        case story = "story_photo"
        case letter = "letter_image"
        case guessMySpot = "guess_my_spot_photo"
        case daily = "daily_answer_media"
        case chat = "thread_media"
        case voice = "voice_note"
        case profile = "profile_photo"
        // A board exposes the ID of a photo selected from one of these three sources.
        case boardSelection
    }

    package let purpose: Purpose
    package let parentID: UUID?
    package let authorID: UUID?
    package private(set) var mediaType: String

    package init(_ purpose: Purpose, parentID: UUID? = nil, authorID: UUID? = nil) {
        self.purpose = purpose
        self.parentID = parentID
        self.authorID = authorID
        mediaType = purpose == .voice ? "voice" : "image"
    }

    package var video: Self {
        var context = self
        context.mediaType = "video"
        return context
    }

    package func accepts(_ item: MediaFileIdentity) -> Bool {
        let allowed = purpose == .boardSelection
            ? ["memory_photo", "story_photo", "guess_my_spot_photo"].contains(item.purpose)
            : item.purpose == purpose.rawValue
        guard allowed, item.mediaType == mediaType,
              parentID == nil || item.parentID == parentID,
              authorID == nil || item.ownerUserID == authorID else { return false }
        if purpose == .profile { return item.parentID == item.ownerUserID && mediaType == "image" }
        return mediaType != "video" || [.chat, .memory, .story].contains(purpose)
    }

    package func cacheKey(for assetID: UUID, encryption: PaeoniaEncryption = .shared) -> MediaCacheKey? {
        guard let identity = try? encryption.requireIdentity() else { return nil }
        if purpose != .profile {
            guard identity.coupleID != nil, identity.partnerID != nil, identity.epochID != nil else { return nil }
        }
        if let authorID, authorID != identity.userID && authorID != identity.partnerID { return nil }
        return MediaCacheKey(assetID: assetID, context: self, identity: identity)
    }
}

package nonisolated struct MediaCacheKey: Hashable, Sendable {
    package let assetID: UUID
    package let context: MediaReadContext
    package let id: UUID
    package let scope: MediaCacheScope

    /// Keep the asset ID as the prefix so deletion can evict every variant at once.
    package var name: String { "\(assetID.encryptionID).\(id.encryptionID).\(scope.suffix)" }

    fileprivate init(assetID: UUID, context: MediaReadContext, identity: EncryptionIdentity) {
        self.assetID = assetID
        self.context = context
        scope = MediaCacheScope(identity)
        let ids = [
            identity.userID, identity.deviceID, identity.coupleID, identity.partnerID, identity.epochID,
            context.parentID, context.authorID, assetID
        ].map { $0?.encryptionID ?? "-" }.joined(separator: ":")
        let name = "media-cache-v1:\(context.purpose.rawValue):\(context.mediaType):\(ids)"
        let hash = SHA256.hash(data: Data(name.utf8))
        id = hash.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }

    package func isCurrent(in encryption: PaeoniaEncryption) -> Bool {
        self == context.cacheKey(for: assetID, encryption: encryption)
    }

    package static func removeFiles(for assetIDs: [UUID], in directory: URL) {
        let ids = Set(assetIDs.map(\.encryptionID))
        guard !ids.isEmpty,
              let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        else { return }
        for file in files where ids.contains(file.lastPathComponent.prefix(36).lowercased()) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

/// The content-specific digest alone cannot identify an owner's obsolete
/// copies. Keep two opaque tags for cleanup without listing raw account IDs.
package nonisolated struct MediaCacheScope: Hashable, Sendable {
    package let owner: UUID
    package let session: UUID

    package var suffix: String { "\(owner.encryptionID).\(session.encryptionID)" }

    package init(_ identity: EncryptionIdentity) {
        let fields = [identity.userID, identity.deviceID, identity.coupleID, identity.partnerID, identity.epochID]
        owner = Self.tag("media-cache-owner-v1:" + identity.userID.encryptionID)
        session = Self.tag("media-cache-session-v1:" + fields.map { $0?.encryptionID ?? "-" }.joined(separator: ":"))
    }

    private static func tag(_ value: String) -> UUID {
        SHA256.hash(data: Data(value.utf8)).withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }
}

/// The same drawing identities are used for checking a link and for retrieving its local preview.
package nonisolated struct DrawingMediaScope: Hashable, Sendable {
    package let purpose: String
    package let parentID: UUID
    package let authorID: UUID

    package init(purpose: String, parentID: UUID, authorID: UUID) {
        self.purpose = purpose
        self.parentID = parentID
        self.authorID = authorID
    }

    package func accepts(_ item: MediaFileIdentity) -> Bool {
        item.purpose == purpose && item.mediaType == "drawing_payload" &&
            item.parentID == parentID && item.ownerUserID == authorID
    }

    package func cacheID(for assetID: UUID, encryption: PaeoniaEncryption) -> UUID? {
        guard let identity = try? encryption.requireIdentity(),
              let couple = identity.coupleID, let partner = identity.partnerID, let epoch = identity.epochID,
              authorID == identity.userID || authorID == partner else { return nil }
        let ids = [identity.userID, identity.deviceID, couple, partner, epoch, parentID, authorID, assetID]
        let name = "drawing-cache-v2:\(purpose):" + ids.map(\.encryptionID).joined(separator: ":")
        let hash = SHA256.hash(data: Data(name.utf8))
        return hash.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }
}
