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

    /// Seals this person's name and photo with their private link and stores the result
    /// on the invite, so whoever opens the link sees who invited them. The server can't open it.
    /// Each invite, name and photo is sent once. A photo that hasn't loaded yet is tried again.
    static func publishPreview(
        for invite: PairingInvite, ownerID: String, name: String?, photoAssetID: UUID?
    ) async throws {
        guard let owner = UUID(uuidString: ownerID) else { throw ContentProtectionError.wrongContext }
        let account = try PaeoniaEncryption.shared.invitationOwner(owner, online: false)
        let key = PublishedPreview(invite: invite.id, account: account, name: name, photo: photoAssetID)
        guard !published.contains(key) else { return }
        let photo: Data? = if let photoAssetID,
            let original = await ProfilePhotoImageProviderFactory.shared?.profilePhotoData(
                for: photoAssetID, ownerID: owner
            ) {
            await PairingInviteCard.thumbnail(of: original)
        } else {
            nil
        }
        let card = PairingInviteCard(name: name, photo: photo)
        guard !card.isEmpty else { return }
        let credential = try store(for: owner).share(
            id: invite.id, code: invite.code, expiresAt: invite.expiresAt, accountHash: account
        )
        let sealed = try credential.sealPreview(card.encoded())
        let client = try PaeoniaConvexClientProvider.shared.client()
        let _: InvitePreviewReceipt = try await client.mutation(
            "pairing:set_invite_preview", args: InvitePreviewRequest(inviteID: invite.id, preview: sealed)
        )
        guard photoAssetID == nil || card.photo != nil else { throw ContentProtectionError.missingKey }
        published.insert(key)
    }

    private struct PublishedPreview: Hashable {
        let invite: UUID
        let account: String
        let name: String?
        let photo: UUID?
    }

    private static var published: Set<PublishedPreview> = []

    /// Opens the inviter's sealed name and photo with the link this phone holds. Nil for a
    /// typed code, which has no link, and for a preview that isn't sealed for this exact link.
    static func openPreview(_ reference: UUID, preview: PairingInvitePreview, code: String) -> PairingInviteCard? {
        guard let sealed = preview.sealedPreview, preview.typedID == nil,
              let credential = try? store().incoming(reference),
              credential.id == preview.inviteID, credential.code == code,
              let data = try? credential.openPreview(sealed) else { return nil }
        return PairingInviteCard.decoded(data)
    }

    static func capture(_ url: URL) throws -> UUID? {
        guard url.fragment() != nil else { return nil }
        let credential = try PrivatePairingInvitation(url: url)
        return try store().capture(credential)
    }

    static func capture(_ code: TypedInvitation.Code) throws -> UUID {
        #if DEBUG
        if PairingInvitationSample.usesTypedFixture {
            guard code.display == "02BCDE 3W7A9F" else { throw ContentProtectionError.malformed }
            return PairingInvitationSample.reference
        }
        #endif
        return try TypedInvitationStore(store: store()).capture(code)
    }

    /// Only the code editor shows the second group of a saved typed code.
    static func typedEntry(_ reference: UUID) -> String? {
        #if DEBUG
        if PairingInvitationSample.usesTypedFixture, reference == PairingInvitationSample.reference {
            return "02BCDE3W7A9F"
        }
        #endif
        let code = try? TypedInvitationStore(store: store()).incoming(reference)
        return code?.display.replacingOccurrences(of: " ", with: "")
    }

    static func typedCode(for invite: PairingInvite, ownerID: String) async throws -> TypedInvitation.Code {
        guard let owner = UUID(uuidString: ownerID) else { throw ContentProtectionError.wrongContext }
        let encryption = PaeoniaEncryption.shared
        let generation = encryption.accessGeneration
        let request = try encryption.invitationRegistration(invite.id, owner: owner)
        let hash = try encryption.invitationOwner(owner, online: true)
        let preview = EncryptionInvitationStore.Preview(
            id: invite.id, code: invite.code, expiresAt: invite.expiresAt, inviterID: owner
        )
        let local = try TypedInvitationStore(store: store(for: owner))
        if let current = try local.read(invite.id), current.binding.device == request.deviceID,
           current.binding.accountHash == hash, current.binding.inviter == owner, current.binding.role == .inviter {
            return current.code
        }
        let client = try PaeoniaConvexClientProvider.shared.client()
        let slot: TypedInvitation.Registration = try await client.mutation("typedInvites:register", args: request)
        try Task.checkCancellation()
        guard generation == encryption.accessGeneration,
              try encryption.invitationOwner(owner, online: true) == hash else { throw ContentProtectionError.revoked }
        let binding = try TypedInvitation.Binding(
            preview, slot: slot.id, device: request.deviceID, ownerHash: hash, role: .inviter
        )
        return try local.issue(binding, locator: slot.locator)
    }

    static func stage(_ reference: UUID, code: String, ownerID: String, preview: PairingInvitePreview) throws -> UUID {
        guard let owner = UUID(uuidString: ownerID), owner != preview.inviterUserID,
              !preview.canRestore, !preview.restoreRequested else { throw ContentProtectionError.wrongContext }
        let hash = try PaeoniaEncryption.shared.invitationOwner(owner, online: true)
        let snapshot = EncryptionInvitationStore.Preview(
            id: preview.inviteID, code: code, expiresAt: preview.expiresAt, inviterID: preview.inviterUserID
        )
        if let slot = preview.typedID {
            let credential = try TypedInvitationStore(store: store()).incoming(reference)
            guard credential.locator == code else { throw ContentProtectionError.wrongContext }
            let device = try PaeoniaEncryption.shared.requireOnlineIdentity().deviceID
            let binding = try TypedInvitation.Binding(
                snapshot, slot: slot, device: device, ownerHash: hash, role: .joiner
            )
            try TypedInvitationStore(store: store(for: owner)).stage(credential, binding: binding)
            return snapshot.id
        }
        let credential = try store().incoming(reference)
        try store(for: owner).stage(credential, preview: snapshot, accountHash: hash)
        return credential.id
    }

    static func discard(_ reference: UUID) {
        #if DEBUG
        guard reference != PairingInvitationSample.reference else { return }
        #endif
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

nonisolated private struct InvitePreviewRequest: Encodable {
    let inviteID: UUID
    let preview: String

    enum CodingKeys: String, CodingKey {
        case inviteID = "p_invite_id"
        case preview = "p_preview"
    }
}

nonisolated private struct InvitePreviewReceipt: Decodable {
    let inviteID: UUID

    enum CodingKeys: String, CodingKey {
        case inviteID = "invite_id"
    }
}

#if DEBUG
/// The local pairing scenario supplies both sides of a scan without opening the Keychain.
enum PairingInvitationSample {
    static let reference = UUID()
    nonisolated static let usesTypedFixture = ProcessInfo.processInfo.arguments.contains(
        "-paeonia-scenario-typed-code"
    )

    static func stage(_ reference: UUID, code: String, owner _: String, preview: PairingInvitePreview) throws -> UUID {
        if usesTypedFixture {
            guard reference == Self.reference, code == "02BCDE", preview.typedID != nil else {
                throw ContentProtectionError.wrongContext
            }
        }
        return preview.inviteID
    }

    nonisolated static func checkPreview(_ code: String, count: inout Int) throws -> UUID? {
        guard usesTypedFixture else { return nil }
        count += 1
        guard count == 1, code == "02BCDE" else { throw ContentProtectionError.malformed }
        return UUID()
    }

    nonisolated static func checkAccept(_ code: String, count: Int, id: UUID?) throws {
        guard usesTypedFixture else { return }
        guard code == "02BCDE", count == 1, id == DeveloperLocalFlowIDs.pairID else {
            throw ContentProtectionError.wrongContext
        }
    }

    static func scan(for seed: DeveloperLocalFlowSeed) -> String? {
        guard [.pairing, .fresh, .paywall].contains(seed),
              ProcessInfo.processInfo.arguments.contains("-paeonia-scenario-invite-qr") else { return nil }
        return partnerURL
    }

    static let partnerURL = try? PrivatePairingInvitation.issue(
        id: DeveloperLocalFlowIDs.pairID, code: "02BCDE", expiresAt: .now.addingTimeInterval(86_400),
        accountHash: DeveloperScenarioFixture.partnerUserID.encryptionID.transcriptHash
    ).url.absoluteString

    static func outgoing(_ invite: PairingInvite) throws -> URL {
        try PrivatePairingInvitation.issue(
            id: invite.id, code: PairingInviteCode.normalized(invite.code),
            expiresAt: .now.addingTimeInterval(invite.expiresAt.timeIntervalSince(DeveloperScenarioFixture.now)),
            accountHash: DeveloperScenarioFixture.currentUserID.encryptionID.transcriptHash
        ).url
    }
}
#endif
