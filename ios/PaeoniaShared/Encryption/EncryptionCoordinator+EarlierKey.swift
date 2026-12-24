import Foundation

extension EncryptionCoordinator {
    package typealias EarlierOffer = EncryptionAccessState.EarlierKey

    /// A late iCloud item can only unlock the matching local backup. A
    /// previous device is never re-enrolled under the superseding identity.
    func earlierAccess(
        in owner: EncryptionPerson, endpoint: Endpoint?
    ) -> (offer: EarlierOffer, archive: PersonalArchive)? {
        guard owner.userID == vault.user, let current = try? owner.current(),
              current.generation > 1, let pins = try? vault.pins() else { return nil }
        let method: EarlierOffer.Method
        if let endpoint {
            guard endpoint.archive.account.transcript == current.transcript else { return nil }
            method = .combine
        } else {
            // A rotated or partner-approved vault is not an unassisted
            // reset. Its removed installations cannot use this route.
            guard (try? owner.verifyUnassistedReset(current)) != nil else { return nil }
            method = .replace
        }
        let readable = endpoint?.archive.archiveKeys ?? [:]
        for old in owner.accounts.sorted(by: { $0.generation > $1.generation }) {
            guard old.supersededAt != nil, readable[old.archiveID] == nil,
                  method == .combine || old.generation + 1 == current.generation else { continue }
            let hash = old.transcript.transcriptHash
            guard pins.contains(where: { $0.user == owner.userID && $0.accountHash == hash }),
                  let saved = try? vault.receipt(hash), saved.account.transcript == old.transcript,
                  let original = try? localEndpoint(saved.account) else { continue }
            return (.init(method: method, current: current.archiveID, source: old.archiveID), original.archive)
        }
        return nil
    }

    package func recoverEarlier(_ selection: EarlierOffer, directory: EncryptionDirectory) async throws {
        let owner = directory.account
        try owner.checkAncestry(vault.pins())
        guard pending == nil, let current = try owner.current(),
              selection.current == current.archiveID else { throw ContentProtectionError.revoked }
        let endpoint = try localEndpoint(current)
        guard let available = earlierAccess(in: owner, endpoint: endpoint),
              available.offer == selection else { throw ContentProtectionError.unverified }
        let next: PersonalArchive
        let reason: VaultReplacement.Reason
        if let endpoint {
            try directory.verifiedOwner(endpoint.archive, installation: endpoint.keys)
            try vault.keepWitness(owner.device(endpoint.keys.id), synchronize: false)
            next = try endpoint.archive.rotated(retaining: directory.coupleID)
            reason = .rotate(endpoint.keys)
        } else {
            try owner.verifyUnassistedReset(current)
            next = try .fresh(userID: vault.user, replacing: current)
            reason = .abandon
        }
        let combined = try next.includingEarlier(available.archive, owner: owner)
        try await replace(current, with: combined, keys: InstallationKeys(), reason: reason)
    }
}

private nonisolated extension EncryptionPerson {
    /// Authenticate how this specific head was installed. A directory label
    /// alone cannot turn a device removal into permission to start again.
    func verifyUnassistedReset(_ head: EncryptionAccount) throws {
        guard let evidence = installation, evidence.kind == "abandon",
              let previous = accounts.first(where: { $0.generation == head.generation - 1 }),
              head.predecessor == previous.transcript.transcriptHash, previous.supersededAt != nil,
              let backup = head.backup, let signature = head.signature else { throw ContentProtectionError.revoked }
        try (head.transcript + "." + backup.base64EncodedString()).verify(signature: signature, key: head.signing)
        let installer = try device(evidence.deviceID)
        guard let certificate = installer.certificate else { throw ContentProtectionError.unverified }
        let signer = try installer.verified(under: head)
        let message = [
            "replace1", "abandon", previous.archiveID.encryptionID, signature.base64EncodedString(),
            certificate.base64EncodedString()
        ].joined(separator: ".")
        try message.verify(signature: evidence.proof, key: signer.key)
    }
}
