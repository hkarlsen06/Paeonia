import Foundation

/// Invitation URLs cross the boundary here. The pairing screens keep only
/// an opaque local reference while the person signs in and decides to join.
@MainActor
enum PrivatePairingInvites {
    static func shareURL(for invite: PairingInvite, ownerID: String) throws -> URL? {
        let encryption = PaeoniaEncryption.shared
        #if DEBUG
        // Local layout fixtures have a public code and no real installation.
        guard (try? encryption.requireIdentity()) != nil else { return nil }
        #endif
        guard let owner = UUID(uuidString: ownerID) else { throw ContentProtectionError.wrongContext }
        let account = try encryption.invitationOwner(owner, online: false)
        let credential = try store(for: owner).share(
            id: invite.id, code: invite.code, expiresAt: invite.expiresAt, accountHash: account
        )
        return try credential.url
    }

    static func capture(_ url: URL) throws -> UUID? {
        guard url.fragment() != nil else { return nil }
        let credential = try PrivatePairingInvitation(url: url)
        return try store().capture(credential)
    }

    static func stage(_ reference: UUID, code: String, ownerID: String, preview: PairingInvitePreview) throws -> UUID {
        guard let owner = UUID(uuidString: ownerID), owner != preview.inviterUserID,
              !preview.canRestore, !preview.restoreRequested else { throw ContentProtectionError.wrongContext }
        let hash = try PaeoniaEncryption.shared.invitationOwner(owner, online: true)
        let credential = try store().incoming(reference)
        let snapshot = EncryptionInvitationStore.Preview(
            id: preview.inviteID, code: code, expiresAt: preview.expiresAt, inviterID: preview.inviterUserID
        )
        try store(for: owner).stage(credential, preview: snapshot, accountHash: hash)
        return credential.id
    }

    static func discard(_ reference: UUID) {
        try? store().discard(reference)
    }

    static func retire(inviteID: UUID, ownerID: String) {
        guard let owner = UUID(uuidString: ownerID) else { return }
        try? store(for: owner).discard(inviteID)
    }

    static func forgetAll(for owner: UUID) throws {
        // Keep a failed deletion in the same retry ledger as the rest of
        // the departing person's private files. Try both namespaces now.
        var failure: (any Error)?
        for user in [owner, nil] {
            do {
                try store(for: user).sweep(all: true)
            } catch {
                failure = error
            }
        }
        if let failure { throw failure }
    }

    private static func store(for owner: UUID? = nil) throws -> EncryptionInvitationStore {
        let deployment = try PaeoniaConvexClientProvider.deploymentURL(in: .main)
        let installation = try EncryptionKeychain.installationID()
        if let owner {
            return EncryptionInvitationStore(EncryptionKeychain(
                user: owner, deployment: deployment, installation: installation
            ))
        }
        return EncryptionInvitationStore(EncryptionKeychain(invitationInbox: deployment, installation: installation))
    }
}
