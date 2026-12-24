import Foundation

/// Independent fields of a media row. Never take them from the description being verified.
nonisolated struct MediaFileIdentity: Codable, Equatable, Sendable {
    let id: UUID
    let ownerUserID: UUID
    let parentID: UUID
    let reserveOperationID: UUID
    let purpose: String
    let mediaType: String

    enum CodingKeys: String, CodingKey {
        case id
        case ownerUserID = "owner_user_id"
        case parentID = "reserved_parent_id"
        case reserveOperationID = "reserved_by_client_operation_id"
        case purpose = "upload_purpose"
        case mediaType = "media_type"
    }

    private var object: String { "\(id.encryptionID):\(parentID.encryptionID):\(mediaType)" }

    func reservation(audience: ContentAudience) -> ContentBinding {
        ContentBinding("media_reserve_\(purpose)", object: object,
                       revision: reserveOperationID.encryptionID, audience: audience)
    }

    func binding(byteSize: Int, sha256: String, audience: ContentAudience) -> ContentBinding {
        ContentBinding("media_\(purpose)", object: object,
                       revision: "\(reserveOperationID.encryptionID):\(byteSize):\(sha256)", audience: audience)
    }

    // A first-day drawing and a profile photo can move from personal to shared. This context
    // stays fixed across the transfer. The signed wrapping authenticates the audience and epoch.
    func context(plaintextLength: Int) -> Data {
        let identity = "paeonia-media-v1:\(ownerUserID.encryptionID):\(purpose):\(object)"
        return Data("\(identity):\(reserveOperationID.encryptionID):\(plaintextLength)".utf8)
    }

    func audience(personal: Bool) throws -> ContentAudience {
        switch purpose {
        case "profile_photo", "widget_drawing_payload":
            return personal ? .personal : .shared
        // The data export still opens "widget_photo" files that 1.0.2 and earlier sent.
        case "memory_photo", "story_photo", "game_drawing_payload", "widget_photo":
            guard !personal else { throw ContentProtectionError.wrongContext }
            return .shared
        case "voice_note", "daily_answer_media", "thread_media", "letter_image", "guess_my_spot_photo",
             "exquisite_corpse_drawing", "exquisite_corpse_strip":
            guard !personal else { throw ContentProtectionError.wrongContext }
            return .gated
        default:
            throw ContentProtectionError.wrongContext
        }
    }

    static let profilePhotoLimit = 1_500_000
    static let widgetPayloadLimit = 2_097_152

    func byteLimit() throws -> Int {
        switch (purpose, mediaType) {
        case ("profile_photo", "image"):
            Self.profilePhotoLimit
        case ("widget_drawing_payload", "drawing_payload"):
            Self.widgetPayloadLimit
        case ("game_drawing_payload", "drawing_payload"), ("exquisite_corpse_drawing", "drawing_payload"),
             ("exquisite_corpse_strip", "drawing_payload"):
            10_485_760
        case ("story_photo", "image"), ("memory_photo", "image"), ("daily_answer_media", "image"),
             ("thread_media", "image"), ("guess_my_spot_photo", "image"), ("letter_image", "image"),
             ("widget_photo", "image"):
            10_485_760
        case ("voice_note", "voice"):
            52_428_800
        case ("story_photo", "video"), ("thread_media", "video"), ("memory_photo", "video"):
            83_886_080
        default:
            throw ContentProtectionError.wrongContext
        }
    }
}

/// Release only on authorized reads. Stories and ordinary visible chat messages can include
/// this to restore dimensions. A gated record such as view-once must wait for its read grant.
nonisolated struct EncryptedMediaReference: Codable, Equatable, Sendable {
    let item: MediaFileIdentity
    let byteSize: Int
    let sha256: String
    let encryptedDescriptor: String

    enum CodingKeys: String, CodingKey {
        case byteSize = "byte_size"
        case sha256
        case encryptedDescriptor = "encrypted_descriptor"
    }

    init(item: MediaFileIdentity, byteSize: Int, sha256: String, encryptedDescriptor: String) {
        self.item = item
        self.byteSize = byteSize
        self.sha256 = sha256
        self.encryptedDescriptor = encryptedDescriptor
    }

    init(from decoder: any Decoder) throws {
        item = try MediaFileIdentity(from: decoder)
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        byteSize = try fields.decode(Int.self, forKey: .byteSize)
        sha256 = try fields.decode(String.self, forKey: .sha256)
        encryptedDescriptor = try fields.decode(String.self, forKey: .encryptedDescriptor)
    }

    func encode(to encoder: any Encoder) throws {
        try item.encode(to: encoder)
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(byteSize, forKey: .byteSize)
        try fields.encode(sha256, forKey: .sha256)
        try fields.encode(encryptedDescriptor, forKey: .encryptedDescriptor)
    }

    func validate() throws {
        let limit = try EncryptedMediaStream.ciphertextLength(for: item.byteLimit())
        guard byteSize > 56, byteSize <= limit, sha256.utf8.count == 64,
              sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              encryptedDescriptor.utf8.count <= 4_096 else {
            throw ContentProtectionError.malformed
        }
    }

    func binding(audience: ContentAudience) -> ContentBinding {
        item.binding(byteSize: byteSize, sha256: sha256, audience: audience)
    }
}
