import CryptoKit
import Foundation

extension EncryptionCoordinator {
    /// A second approval covers items that have since been released, or history
    /// the partner still has after the requester started over. No account key
    /// changes. Only a current, already trusted installation may finish it.
    package func acceptHistory(
        _ bytes: Data, request: EncryptionRequest, directory: EncryptionDirectory, waiting: Pending
    ) async throws {
        let history = try JSONDecoder().decode(ReleasedHistory.self, from: bytes)
        _ = try history.validated(for: request, directory: directory)
        guard request.scope == .history, let endpoint = try localEndpoint(waiting.owner),
              endpoint.keys.id == request.device.id, endpoint.keys.id == waiting.keys.id,
              let session = try await verified(directory, endpoint: endpoint).session,
              session.identity.epochID == request.epochID else { throw ContentProtectionError.unverified }

        if let grant = history.grant { _ = try await recoverItems(grant) }
        let receipt = try history.receipt(for: request.id, using: session)
        try Task.checkCancellation()
        try await remote.acceptHistory(request.id, receipt: receipt)
    }

    func restoreApprovals(
        _ session: inout EncryptionSession, directory: EncryptionDirectory, original: ReleasedHistory?
    ) async throws {
        var grants: [HistoryGrant] = []
        // A backup can predate the approved pages. Restoring an archive cannot
        // recreate those pages or revive an expired delivery authorization.
        if let original, original.coupleID == session.identity.coupleID, let grant = original.grant,
           directory.account.historyID == grant.id {
            grants.append(grant)
        }
        if let update = directory.account.historyUpdate {
            let history = try ReleasedHistory.accepted(update, using: session, epochs: directory.epochs)
            for (period, key) in history.epochs where session.epochs[period] == nil {
                let candidate = SymmetricKey(data: key)
                if let old = session.released[period], old != candidate {
                    throw ContentProtectionError.conflictingRevision
                }
                session.released[period] = candidate
            }
            if let grant = history.grant { grants.append(grant) }
        }
        for grant in grants {
            let items = try await recoverItems(grant)
            for (digest, item) in items {
                if let old = session.releasedItems[digest], old != item {
                    throw ContentProtectionError.conflictingRevision
                }
                session.releasedItems[digest] = item
            }
        }
        let retained = Set(grants.map(\.id))
        session.updateHistoryRevision(grants: retained)
        recoveredItems = recoveredItems.filter { retained.contains($0.key) }
    }
}

nonisolated extension ReleasedHistory {
    private func binding(revision: String) -> ContentBinding {
        let object = [coupleID.encryptionID, epochID.encryptionID, grant?.id.encryptionID ?? "-"]
        return ContentBinding(
            "accepted_history", object: object.joined(separator: ":"), revision: revision, audience: .personal
        )
    }

    package func receipt(for request: UUID, using session: EncryptionSession) throws -> String {
        guard session.identity.coupleID == coupleID, session.identity.epochID == epochID else {
            throw ContentProtectionError.wrongContext
        }
        let header = try SealedContentHeader(
            identity: session.identity, archive: session.archiveID, binding: binding(revision: request.encryptionID)
        )
        return try ContentCipher.seal(JSONEncoder().encode(self), header: header, using: session)
    }

    /// A replacement can carry the original signing certificate and the
    /// owner's earlier archive key. Consent is still scoped to this couple.
    package static func accepted(
        _ value: String, using session: EncryptionSession, epochs records: [RelationshipEpoch]
    ) throws -> Self {
        let packet = try ContentCipher(value)
        let header = packet.header
        guard header.author == session.identity.userID, header.binding.audience == .personal,
              header.binding.kind == "accepted_history", UUID(uuidString: header.binding.revision) != nil else {
            throw ContentProtectionError.wrongContext
        }
        let receipt = try JSONDecoder().decode(Self.self, from: packet.open(using: session))
        let eligible = Set(records.filter { $0.coupleID == receipt.coupleID && $0.acceptance != nil }.map(\.id))
        guard receipt.coupleID == session.identity.coupleID, receipt.epochs[receipt.epochID] != nil,
              receipt.binding(revision: header.binding.revision) == header.binding,
              Set(receipt.epochs.keys).isSubset(of: eligible),
              receipt.epochs.values.allSatisfy({ $0.count == 32 }) else {
            throw ContentProtectionError.wrongContext
        }
        return receipt
    }
}
