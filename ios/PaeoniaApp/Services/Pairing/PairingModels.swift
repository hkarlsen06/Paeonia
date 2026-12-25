import Foundation

typealias PairingClientOperation = SyncClientOperation

nonisolated struct PairingInvite: Equatable, Sendable {
    let id: UUID
    let code: String
    let joinURL: URL
    let expiresAt: Date
}

nonisolated enum PairingInviteValidationStatus: Decodable, Equatable, Sendable {
    case pending
    case accepted
    case revoked
    case expired
    case notFound
    case unknown(String)

    init(from decoder: Decoder) throws {
        let rawValue = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: rawValue)
    }

    init(rawValue: String) {
        switch rawValue {
        case "pending":
            self = .pending
        case "accepted":
            self = .accepted
        case "revoked":
            self = .revoked
        case "expired":
            self = .expired
        case "not_found":
            self = .notFound
        default:
            self = .unknown(rawValue)
        }
    }
}

nonisolated struct PairingInviteValidation: Decodable, Equatable, Sendable {
    let inviteID: UUID?
    let status: PairingInviteValidationStatus
    let expiresAt: Date?

    enum CodingKeys: String, CodingKey {
        case inviteID = "invite_id"
        case status
        case expiresAt = "expires_at"
    }
}

nonisolated struct PairingInvitePreview: Decodable, Equatable, Sendable {
    let inviteID: UUID
    let inviterUserID: UUID
    /// From the opened card. Never decoded from the server, which could name anyone.
    var inviterDisplayName: String?
    let expiresAt: Date
    let hasSafetyWarning: Bool
    /// Only present when the lookup identified a private, device-specific code.
    var typedID: UUID?
    /// A signed link to the inviter's profile photo. Never decoded from the server, for the
    /// same reason as the name. Local scenarios set it.
    var inviterPhotoURL: URL?
    /// The two were a couple before, and what they shared can still come back if both say yes.
    var canRestore = false
    /// This person already asked to bring it back and waits for the inviter's answer.
    var restoreRequested = false
    /// What the inviter made before this person joined, which waits for them to unwrap.
    /// Empty for a flagged or restorable invite.
    var firstDayGifts: [PairingInviteGift] = []
    /// The inviter's name and photo, sealed with the private link (`PairingInviteCard`).
    /// Nil for a typed code and for an inviter whose phone hasn't sealed one yet.
    var sealedPreview: String?
    /// The photo from the opened card. Never decoded from the server.
    var inviterPhotoData: Data?

    enum CodingKeys: String, CodingKey {
        case inviteID = "invite_id"
        case inviterUserID = "inviter_user_id"
        case expiresAt = "expires_at"
        case hasSafetyWarning = "has_safety_warning"
        case typedID = "typed_id"
        case canRestore = "can_restore"
        case restoreRequested = "restore_requested"
        case firstDayGifts = "first_day_gifts"
        case sealedPreview = "sealed_preview"
    }
}

/// A kind of first day content the inviter made before the partner joined.
nonisolated enum PairingInviteGift: String, Decodable, Sendable {
    case drawing
    case answer
}

nonisolated enum PairingJoinResult: Equatable, Sendable {
    case paired(coupleID: UUID)
    /// The inviter is asked whether the two bring back what they had. Either answer pairs them.
    case waitingForPartner
}

/// The inviter's answer to bringing back what the two had.
nonisolated struct RelationshipRestoreAnswer: Decodable, Equatable, Sendable {
    /// Nil when the question no longer stands, such as when the other person deleted their account.
    let coupleID: UUID?
    /// The old couple came back. False for a fresh start, chosen or because it was too late.
    let restored: Bool

    enum CodingKeys: String, CodingKey {
        case coupleID = "couple_id"
        case restored
    }
}
