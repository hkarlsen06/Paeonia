import Foundation

nonisolated extension PaeoniaConvexClient {
    /// Gives the verified partner a copy of this person's current name. Call after a verified login,
    /// pairing or epoch change. Does nothing without a verified pair, a sealed name or when the
    /// current copy is already there.
    package func shareProfileNameIfNeeded() async throws {
        let identity = try encryption.requireIdentity()
        guard let couple = identity.coupleID, identity.partnerID != nil, let epoch = identity.epochID else { return }
        let state: ProfileNameState? = try await query("identity:get_profile_name_share")
        guard let state, !state.shared, state.coupleID == couple, let name = state.displayName,
              let revision = state.nameRevision else { return }
        guard state.userID == identity.userID else { throw ContentProtectionError.wrongContext }
        // A name sealed to a lost personal key waits for a replacement from `seedProfileNameIfAbsent`.
        guard try !ProfileProtection.ownNameIsLost(name, revision: revision, encryption: encryption) else { return }
        let text = try ProfileProtection.openOwnName(name, revision: revision, encryption: encryption)
        let shared = try encryption.sealText(
            text, for: ProfileProtection.sharedNameBinding(identity.userID, revision, epoch: epoch)
        )
        guard try encryption.requireIdentity() == identity else { throw ContentProtectionError.revoked }
        try await mutation("identity:share_profile_name", args: [
            "p_name_revision": revision.encryptionID, "p_shared_display_name": shared,
        ])
    }

    /// Seals the provider's name (Apple, Google or Clerk on this device) as the account name when the
    /// account has none, or when its only name is sealed to a personal key this device verified it no
    /// longer has. Returns false when there was nothing to do. A name this device can read wins,
    /// including one another device saved meanwhile: the server replaces only the revision checked here.
    @discardableResult
    package func seedProfileNameIfAbsent(_ providerName: String?) async throws -> Bool {
        guard let name = ProfileProtection.providerName(providerName) else { return false }
        let identity = try encryption.requireIdentity()
        let state: ProfileNameState? = try await query("identity:get_profile_name_share")
        guard let state else { return false }
        guard state.userID == identity.userID else { throw ContentProtectionError.wrongContext }
        var replaces: UUID?
        if let current = state.displayName {
            guard let revision = state.nameRevision else { throw ContentProtectionError.malformed }
            guard try ProfileProtection.ownNameIsLost(current, revision: revision, encryption: encryption) else {
                return false
            }
            replaces = revision
        }
        let sealed = try ProfileProtection.sealedName(name, revision: UUID(), encryption: encryption)
        try await mutation("identity:set_profile_name", args: SeedProfileName(
            displayName: sealed["p_display_name"] as? String ?? "",
            nameRevision: sealed["p_name_revision"] as? String ?? "",
            sharedDisplayName: sealed["p_shared_display_name"] as? String,
            replacesRevision: replaces?.encryptionID
        ))
        return true
    }

    private struct ProfileNameState: Decodable {
        let userID: UUID
        let displayName: String?
        let nameRevision: UUID?
        let coupleID: UUID?
        let shared: Bool

        enum CodingKeys: String, CodingKey {
            case userID = "user_id"
            case displayName = "display_name"
            case nameRevision = "name_revision"
            case coupleID = "couple_id"
            case shared
        }
    }

    private struct SeedProfileName: Encodable {
        let displayName: String
        let nameRevision: String
        let sharedDisplayName: String?
        let replacesRevision: String?

        enum CodingKeys: String, CodingKey {
            case displayName = "p_display_name"
            case nameRevision = "p_name_revision"
            case sharedDisplayName = "p_shared_display_name"
            case ifAbsent = "p_if_absent"
            case replacesRevision = "p_replaces_revision"
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(displayName, forKey: .displayName)
            try container.encode(nameRevision, forKey: .nameRevision)
            try container.encodeIfPresent(sharedDisplayName, forKey: .sharedDisplayName)
            if let replacesRevision {
                try container.encode(replacesRevision, forKey: .replacesRevision)
            } else {
                try container.encode(true, forKey: .ifAbsent)
            }
        }
    }
}
