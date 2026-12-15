import Foundation

/// Closed accounts have no live directory. Prove possession of this installation's existing
/// key for a single ready copy. Nothing here enrolls a phone, writes keys or opens paired mode.
nonisolated struct DataExportOwner: Sendable {
    let vault: @Sendable (UUID) throws -> EncryptionVault
    let read: @Sendable (Proof) async throws -> EncryptionPerson?

    struct Proof: Encodable, Sendable {
        @EncryptionID var exportID: UUID
        @EncryptionID var archiveID: UUID
        @EncryptionID var deviceID: UUID
        let signature: Data

        enum CodingKeys: String, CodingKey {
            case exportID = "p_export_id"
            case archiveID = "p_archive_id"
            case deviceID = "p_device_id"
            case signature = "p_signature"
        }
    }

    func unlock(_ export: DataExport) async throws -> PaeoniaEncryption {
        let isolated = PaeoniaEncryption.inMemory()
        guard let archive = export.ownerArchiveID, export.isReady() else { throw DataExportServiceError.notAvailable }
        do {
            let local = try vault(export.userID)
            guard local.user == export.userID else { throw ContentProtectionError.wrongContext }
            guard let keys = try local.installation(for: archive),
                  let secret = try local.secret(for: archive, synchronized: false) else { return isolated }
            let transcript = [
                "export-owner1", local.user.encryptionID, export.id.encryptionID,
                archive.encryptionID, keys.id.encryptionID
            ].joined(separator: ".")
            let proof = try Proof(
                exportID: export.id, archiveID: archive, deviceID: keys.id,
                signature: transcript.signed(by: keys.signing)
            )
            try Task.checkCancellation()
            guard let owner = try await read(proof) else { return isolated }
            try Task.checkCancellation()
            guard owner.userID == local.user, let head = try owner.current(), head.archiveID == archive else {
                throw ContentProtectionError.wrongContext
            }
            try owner.checkAncestry(local.pins())
            let personal = try PersonalArchive.recover(head, userID: local.user, secret: secret)
            let directory = EncryptionDirectory(account: owner, partner: nil, coupleID: nil, epochs: [], requests: [])
            isolated.install(try directory.session(
                archive: personal, installation: keys, pin: EncryptionPin(owner: head)
            ))
        } catch ContentProtectionError.locked, ContentProtectionError.missingKey, ContentProtectionError.revoked {
            // Leave protected fields unavailable. A login alone still permits the account metadata.
            return isolated
        }
        return isolated
    }
}
