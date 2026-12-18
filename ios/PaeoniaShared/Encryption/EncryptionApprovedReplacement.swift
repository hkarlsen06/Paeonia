import Foundation

/// A local pointer to an already authenticated, fully staged replacement. The
/// one-time transfer code and the partner's transfer packet are never persisted.
/// Its original request has to remain live and match on every subsequent try.
nonisolated struct ApprovedReplacement: Codable, Sendable {
    let owner: String
    let latest: String
    let issuer: String
    let request: UUID
    let signature: Data
    let expires: Date

    var name: String { "approved." + owner + "." + request.encryptionID }
}

nonisolated extension EncryptionVault {
    func stageApproval(for change: VaultReplacement, request: EncryptionRequest, issuer: EncryptionAccount) throws {
        guard let signature = request.signature else { throw ContentProtectionError.unverified }
        let authorized = try ApprovedReplacement(
            owner: change.account.predecessor, latest: change.account.transcript.transcriptHash,
            issuer: issuer.transcript.transcriptHash, request: request.id,
            signature: signature, expires: request.expiration
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        try put(encoder.encode(authorized), at: authorized.name)
    }

    func stopApproval(_ id: UUID) throws {
        try put(Data([1]), at: "stopped." + id.encryptionID)
    }

    func activeApproval(replacing account: EncryptionAccount) throws -> ApprovedReplacement? {
        var found: ApprovedReplacement?
        let owner = account.transcript.transcriptHash
        for name in try storage.names(synchronized: false) where name.hasPrefix("approved." + owner + ".") {
            guard let bytes = try item(name) else { continue }
            let saved = try JSONDecoder().decode(ApprovedReplacement.self, from: bytes)
            guard saved.name == name, saved.owner == owner else { throw ContentProtectionError.wrongContext }
            guard saved.expires > .now, try item("stopped." + saved.request.encryptionID) == nil else { continue }
            guard found == nil else { throw ContentProtectionError.conflictingRevision }
            found = saved
        }
        return found
    }
}

extension EncryptionCoordinator {
    func resumeApproval(
        _ saved: ApprovedReplacement, owner: EncryptionAccount, directory: EncryptionDirectory
    ) async throws -> EncryptionResolution {
        let request: EncryptionRequest
        do {
            request = try await remote.fetchRequest(saved.request)
        } catch ContentProtectionError.expired {
            try vault.stopApproval(saved.request)
            return try await unlock(fetch(), allowEnrollment: true)
        }
        guard request.id == saved.request, request.signature == saved.signature,
              let issuer = directory.partner, try issuer.current()?.transcript.transcriptHash == saved.issuer,
              let record = try vault.receipt(saved.latest), record.account.transcript.transcriptHash == saved.latest,
              record.evidence.kind == "released", try record.evidence.requestHash == request.transcript.transcriptHash,
              request.device.transcript == record.device.transcript,
              let endpoint = try localEndpoint(record.account), let history = endpoint.archive.released else {
            throw ContentProtectionError.conflictingRevision
        }
        try record.validate(predecessor: owner, directory: directory.account)
        try request.validateProposal(endpoint.keys, owner: owner, expectedScope: .released)
        _ = try request.verifiedApproval(from: issuer)
        _ = try history.validated(for: request, directory: directory)
        if let grant = history.grant { _ = try await recoverItems(grant) }
        try Task.checkCancellation()
        if try localEndpoint(owner) != nil {
            try vault.stopApproval(request.id)
            try? await remote.decline(request.id)
            return try await unlock(fetch(), allowEnrollment: true)
        }
        let authorization = VaultReplacement.Authorization(
            kind: "released", requestID: request.id.encryptionID, requestHash: record.evidence.requestHash
        )
        // Another installation may have signed in since the first try.
        try await signOutOtherInstallations()
        try await remote.replace(VaultReplacement(
            account: record.account, device: record.device, proof: record.evidence.proof, authorization: authorization
        ))
        try vault.recordReplacement(record)
        return try await unlock(fetch(), allowEnrollment: false)
    }
}
