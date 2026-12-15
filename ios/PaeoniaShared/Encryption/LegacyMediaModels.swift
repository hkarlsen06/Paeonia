import CryptoKit
import Foundation

/// These fields travel only to the authorized owner during an active import.
/// The on-disk retry receipt contains the sealed replacement, never this source.
nonisolated struct LegacyMediaSource: Decodable, Sendable {
    let item: MediaFileIdentity
    let parentKind: String
    let personal: Bool
    let shareProfile: Bool
    let metadata: EncryptedMediaMetadata
    let byteSize: Int
    let sha256: String
    let accessibilityText: String?
    let geometry: WidgetDrawingGeometry?

    private enum Keys: String, CodingKey {
        case personal, width, height, sha256, geometry
        case parentKind = "reserved_parent_kind"
        case byteSize = "byte_size"
        case mimeType = "mime_type"
        case fileExtension = "file_extension"
        case durationMs = "duration_ms"
        case shareProfile = "share_profile"
        case accessibilityText = "accessibility_text"
    }

    init(from decoder: any Decoder) throws {
        item = try MediaFileIdentity(from: decoder)
        let fields = try decoder.container(keyedBy: Keys.self)
        personal = try fields.decode(Bool.self, forKey: .personal)
        parentKind = try fields.decode(String.self, forKey: .parentKind)
        shareProfile = try fields.decode(Bool.self, forKey: .shareProfile)
        byteSize = try fields.decode(Int.self, forKey: .byteSize)
        sha256 = try fields.decode(String.self, forKey: .sha256)
        accessibilityText = try fields.decodeIfPresent(String.self, forKey: .accessibilityText)
        geometry = try fields.decodeIfPresent(WidgetDrawingGeometry.self, forKey: .geometry)
        metadata = try EncryptedMediaMetadata(
            mimeType: fields.decode(String.self, forKey: .mimeType),
            fileExtension: fields.decode(String.self, forKey: .fileExtension),
            width: fields.decodeIfPresent(Int.self, forKey: .width),
            height: fields.decodeIfPresent(Int.self, forKey: .height),
            durationMs: fields.decodeIfPresent(Int.self, forKey: .durationMs)
        )
    }

    private var hasExpectedParent: Bool {
        switch item.purpose {
        case "profile_photo": parentKind == "profile_photo"
        case "memory_photo": parentKind == "memory_media"
        case "thread_media": parentKind == "thread_message_media"
        case "daily_answer_media": parentKind == "daily_answer_media"
        case "voice_note": ["memory_media", "thread_message_media", "daily_answer_media"].contains(parentKind)
        case "story_photo": parentKind == "story"
        case "letter_image": parentKind == "letter"
        case "widget_photo": parentKind == "widget_photo"
        case "widget_drawing_payload": parentKind == "widget_drawing_revision"
        case "game_drawing_payload": parentKind == "game_move"
        case "guess_my_spot_photo": parentKind == "guess_my_spot_round"
        case "exquisite_corpse_drawing", "exquisite_corpse_strip": parentKind == "exquisite_corpse_part"
        default: false
        }
    }

    func validate(owner: EncryptionIdentity) throws {
        guard hasExpectedParent, item.ownerUserID == owner.userID, personal || owner.coupleID != nil,
              !shareProfile || (item.purpose == "profile_photo" && owner.partnerID != nil),
              item.purpose != "profile_photo" || (personal && item.parentID == owner.userID),
              (geometry != nil) == (item.purpose == "widget_drawing_payload"),
              geometry == nil || personal == (owner.coupleID == nil) else {
            throw ContentProtectionError.wrongContext
        }
        _ = try item.audience(personal: personal)
        guard sha256.utf8.count == 64, sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              byteSize > 0, byteSize <= (try item.byteLimit()) else { throw ContentProtectionError.malformed }
        if let accessibilityText {
            guard accessibilityText.unicodeScalars.count <= (geometry == nil ? 2_000 : 500) else {
                throw LegacyMediaError.unsupported
            }
        }
        do {
            try geometry?.validate()
            try metadata.validate(for: item, length: byteSize)
        } catch ContentProtectionError.malformed {
            throw LegacyMediaError.unsupported
        }
    }

    var boundsScope: SealedWidgetBounds.Scope {
        .init(mediaID: item.id, revisionID: item.parentID, author: item.ownerUserID, personal: personal)
    }

    func descriptionBinding(ticket: UUID) -> ContentBinding {
        let byAsset = parentKind == "memory_media" || parentKind == "thread_message_media"
        return ContentBinding(
            "media_description", object: (byAsset ? item.id : item.parentID).encryptionID,
            revision: ticket.encryptionID, audience: personal ? .personal : .gated
        )
    }
}

nonisolated enum LegacyMediaError: Error {
    case unsupported
    case verificationFailed
}

nonisolated struct LegacyMediaPage: Decodable {
    struct Item: Decodable {
        let assetID: UUID
        let version: String
        enum CodingKeys: String, CodingKey {
            case assetID = "asset_id"
            case version
        }
    }
    let items: [Item]
    let cursor: String?
    let unsupported: Int
}

nonisolated struct LegacyMediaTicket: Decodable, Sendable {
    let ticket: UUID
    let version: String
    let source: LegacyMediaSource
    let uploadURL: URL?
    let staged: LegacyMediaReplacement?

    enum CodingKeys: String, CodingKey {
        case ticket, version, source, staged
        case uploadURL = "upload_url"
    }
}

nonisolated struct LegacyMediaReplacement: Codable, Sendable, Equatable {
    let byteSize: Int
    let sha256: String
    let encryptedDescriptor: String
    let sharedDescriptor: String?
    let accessibilityText: String?
    let sealedBounds: String?

    enum CodingKeys: String, CodingKey {
        case byteSize = "byte_size"
        case sha256
        case encryptedDescriptor = "encrypted_descriptor"
        case sharedDescriptor = "shared_encrypted_descriptor"
        case accessibilityText = "accessibility_text"
        case sealedBounds = "sealed_bounds"
    }

    func reference(item: MediaFileIdentity) -> EncryptedMediaReference {
        .init(item: item, byteSize: byteSize, sha256: sha256, encryptedDescriptor: encryptedDescriptor)
    }
}

nonisolated struct LegacyMediaStageRequest: Encodable {
    let ticket: UUID
    let storageID: String
    let replacement: LegacyMediaReplacement
    let proof: String

    private enum Keys: String, CodingKey {
        case ticket, proof
        case storageID = "storage_id"
    }

    func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: Keys.self)
        try fields.encode(ticket.encryptionID, forKey: .ticket)
        try fields.encode(storageID, forKey: .storageID)
        try fields.encode(proof, forKey: .proof)
        try replacement.encode(to: encoder)
    }

    static func action(
        ticket: UUID, challenge: UUID, storageID: String, replacement: LegacyMediaReplacement
    ) -> String {
        let fields = [
            challenge.encryptionID, storageID, String(replacement.byteSize), replacement.sha256,
            replacement.encryptedDescriptor, replacement.sharedDescriptor ?? "",
            replacement.accessibilityText ?? "", replacement.sealedBounds ?? ""
        ]
        return "media-stage:\(ticket.encryptionID):\(LegacyMediaDigest.text(fields.joined(separator: "\n")))"
    }
}

nonisolated enum LegacyMediaDigest {
    static func text(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).paeoniaHexString
    }

    static func file(_ url: URL, count: Int) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard try file.seekToEnd() == count else { throw LegacyMediaError.verificationFailed }
        try file.seek(toOffset: 0)
        var hash = SHA256()
        var remaining = count
        while remaining > 0 {
            try Task.checkCancellation()
            try autoreleasepool {
                let size = min(remaining, 1_048_576)
                hash.update(data: try EncryptedMediaStream.readExactly(size, from: file))
                remaining -= size
            }
        }
        return hash.finalize().paeoniaHexString
    }

    static func compare(_ source: URL, _ result: URL, count: Int) throws {
        let original = try FileHandle(forReadingFrom: source)
        defer { try? original.close() }
        let opened = try FileHandle(forReadingFrom: result)
        defer { try? opened.close() }
        guard try original.seekToEnd() == count, try opened.seekToEnd() == count else {
            throw LegacyMediaError.verificationFailed
        }
        try original.seek(toOffset: 0)
        try opened.seek(toOffset: 0)
        var remaining = count
        while remaining > 0 {
            try Task.checkCancellation()
            try autoreleasepool {
                let size = min(remaining, 1_048_576)
                let expected = try EncryptedMediaStream.readExactly(size, from: original)
                guard try EncryptedMediaStream.readExactly(size, from: opened) == expected else {
                    throw LegacyMediaError.verificationFailed
                }
                remaining -= size
            }
        }
    }
}
