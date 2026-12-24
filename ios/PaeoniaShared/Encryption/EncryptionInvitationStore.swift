import Foundation

/// Routing metadata can only narrow eligibility. Neither this response nor
/// the public invite code can stand in for a credential on the device.
package nonisolated struct PrivateInvitationRoute: Codable, Sendable {
    @EncryptionID package var id: UUID
    @EncryptionID package var inviterID: UUID
    @EncryptionID var joinerID: UUID
    package let expiresAt: String
    package var typed: TypedInvitation.Route?

    enum CodingKeys: String, CodingKey {
        case id, typed
        case inviterID = "inviter_id"
        case joinerID = "joiner_id"
        case expiresAt = "expires_at"
    }
}

package nonisolated protocol PrivateInvitationRemoving: Sendable {
    func removePrivateInvitationItem(named name: String) throws
}

package nonisolated struct EncryptionInvitationStore: Sendable {
    package let storage: any EncryptionStorage

    package init(_ storage: any EncryptionStorage) { self.storage = storage }

    private struct Entry: Codable {
        let url: URL
        let accountHash: String?
        let invitedBy: UUID?
    }

    private struct Claim: Codable {
        let proposal: RelationshipEpoch
        let expiresAt: Date
    }

    package struct Preview {
        package let id: UUID
        package let code: String
        package let expiresAt: Date
        package let inviterID: UUID

        package init(id: UUID, code: String, expiresAt: Date, inviterID: UUID) {
            self.id = id
            self.code = code
            self.expiresAt = expiresAt
            self.inviterID = inviterID
        }
    }

    private struct Observation: Codable {
        let id: UUID
        let couple: UUID
        let expiresAt: Date
    }

    private static let prefix = "private-invite1."
    private static let intent = "private-pair1."
    private static let seen = "private-seen1."
    private static let closed = "private-closed1."

    package static func isBearer(
        _ name: String
    ) -> Bool { name.hasPrefix(prefix) || TypedInvitationStore.isBearer(name) }

    package static func isCredential(_ name: String) -> Bool {
        [prefix, intent, seen, closed].contains { name.hasPrefix($0) } || TypedInvitationStore.isRecord(name)
    }

    /// The only identifier allowed into the pending invitation preferences.
    package func capture(_ credential: PrivatePairingInvitation) throws -> UUID {
        try sweep()
        let names = try storage.names(synchronized: false).filter(Self.isBearer)
        guard names.count < 16 else { throw ContentProtectionError.unverified }
        let reference = UUID()
        try save(Entry(url: credential.url, accountHash: nil, invitedBy: nil), name: name(reference))
        return reference
    }

    package func incoming(_ reference: UUID) throws -> PrivatePairingInvitation {
        guard let entry = try entry(reference), entry.accountHash == nil else {
            throw ContentProtectionError.missingKey
        }
        return try PrivatePairingInvitation(url: entry.url)
    }

    package func share(
        id: UUID, code: String, expiresAt: Date, accountHash: String
    ) throws -> PrivatePairingInvitation {
        try sweep()
        guard try claim(id) == nil, try item(Self.seen, id) == nil, try item(Self.closed, id) == nil else {
            throw ContentProtectionError.staleRevision
        }
        if let stored = try entry(id) {
            let credential = try PrivatePairingInvitation(url: stored.url)
            guard let previous = stored.accountHash, stored.invitedBy == nil, credential.id == id,
                  credential.code == code, credential.expires(with: expiresAt),
                  credential.matches(accountHash: previous) else { throw ContentProtectionError.wrongContext }
            if previous == accountHash { return credential }
            // The unpaired owner replaced their key. A link they shared
            // earlier cannot authenticate this new account.
            try discard(id)
        }
        let credential = try PrivatePairingInvitation.issue(
            id: id, code: code, expiresAt: expiresAt, accountHash: accountHash
        )
        try save(Entry(url: credential.url, accountHash: accountHash, invitedBy: nil), name: name(id))
        return credential
    }

    /// Run before accepting the invite. Either the subscription or the
    /// mutation response can arrive first, including on a relaunched app.
    package func stage(
        _ credential: PrivatePairingInvitation, preview: Preview, accountHash: String
    ) throws {
        try sweep()
        guard credential.id == preview.id, credential.code == preview.code, credential.expires(with: preview.expiresAt),
              credential.expiresAt > Date.now, try claim(preview.id) == nil else {
            throw ContentProtectionError.wrongContext
        }
        let entry = try Entry(url: credential.url, accountHash: accountHash, invitedBy: preview.inviterID)
        try save(entry, name: name(preview.id))
    }

    package func credential(_ route: PrivateInvitationRoute, pair: VerifiedPair) throws -> InvitationCredential? {
        guard route.typed == nil else { return nil }
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        guard let stored = try entry(route.id), stored.accountHash == pair.own.transcript.transcriptHash,
              let inviter = [pair.own, pair.peer].first(where: { $0.userID == route.inviterID }),
              route.inviterID != route.joinerID, [pair.own.userID, pair.peer.userID].contains(route.joinerID),
              stored.invitedBy == (pair.own.userID == route.inviterID ? nil : route.inviterID),
              try storage.read(Self.closed + route.id.encryptionID, synchronized: false) == nil,
              let expiry = try? Date(route.expiresAt, strategy: format)
        else { return nil }
        let link = try PrivatePairingInvitation(url: stored.url)
        guard link.id == route.id, link.expires(with: expiry),
              link.matches(accountHash: inviter.transcript.transcriptHash) else { return nil }
        try observe(route.id, couple: pair.coupleID, expiresAt: link.expiresAt)
        return link.credential
    }

    package func observe(_ id: UUID, couple: UUID, expiresAt: Date) throws {
        guard try item(Self.closed, id) == nil else { throw ContentProtectionError.staleRevision }
        let seen = Observation(id: id, couple: couple, expiresAt: expiresAt)
        try save(seen, name: Self.seen + id.encryptionID)
    }

    /// Before a signed proposal exists there may be no relationship pin.
    /// Remember a departure even if an acceptance reply was lost. Merely
    /// staging and refreshing while still unpaired must not burn an invite.
    func retireAfterDeparture(keeping couple: UUID?) throws {
        for key in try storage.names(synchronized: false) where key.hasPrefix(Self.seen) {
            guard let id = UUID(uuidString: String(key.dropFirst(Self.seen.count))) else { continue }
            do {
                guard let data = try storage.read(key, synchronized: false) else { continue }
                let record = try JSONDecoder().decode(Observation.self, from: data)
                guard record.id == id else { throw ContentProtectionError.wrongContext }
                guard record.couple != couple else { continue }
                try save(record, name: Self.closed + id.encryptionID)
                try discard(id)
                try remove(key)
            } catch {
                // Keep the marker as a barrier. Its bytes must still match
                // exactly before this invitation can authorize anything.
                // One damaged item cannot keep the others open.
                if couple == nil { try? discard(id) }
            }
        }
    }

    /// Reserve exactly one signed proposal before making either network
    /// write. Public receipts survive removal of the bearer until expiry.
    package func reserve(_ proposal: RelationshipEpoch, for credential: InvitationCredential) throws {
        guard credential.expiresAt > .now else { throw ContentProtectionError.expired }
        if let existing = try claim(credential.id) {
            guard existing.transcript == proposal.transcript, existing.signature == proposal.signature else {
                throw ContentProtectionError.conflictingRevision
            }
            return
        }
        let claim = Claim(proposal: proposal, expiresAt: credential.expiresAt)
        try save(claim, name: Self.intent + credential.id.encryptionID)
    }

    package func claim(_ id: UUID) throws -> RelationshipEpoch? {
        guard let data = try storage.read(Self.intent + id.encryptionID, synchronized: false) else { return nil }
        let reserved = try JSONDecoder().decode(Claim.self, from: data)
        guard reserved.expiresAt > .now else { throw ContentProtectionError.expired }
        return reserved.proposal
    }

    package func discard(_ id: UUID) throws {
        try remove(name(id))
        try remove(TypedInvitationStore.key(for: id))
        try remove(TypedInvitationStore.inboxKey(for: id))
    }

    /// A verified relationship ends every invitation this account still holds. One the
    /// service never routed has no observation to find it by, and could otherwise
    /// vouch for whoever holds a leaked copy until it expires.
    func discardCompleted() {
        guard let names = try? storage.names(synchronized: false) else { return }
        for key in names where Self.isBearer(key) { try? remove(key) }
    }

    package func sweep(all: Bool = false) throws {
        guard storage is any PrivateInvitationRemoving else { return }
        let keys = try storage.names(synchronized: false).filter(Self.isCredential)
        if all {
            // Sign-out removes every bearer without reading it. Preserve the
            // public receipts and retry a failed deletion via the purge ledger.
            for key in keys where Self.isBearer(key) { try? remove(key) }
            guard try !storage.names(synchronized: false).contains(where: Self.isBearer) else {
                throw ContentProtectionError.locked
            }
            return
        }
        for key in keys {
            // Unreadable evidence stays in place. Reading or reserving that
            // particular invitation still requires valid, matching bytes.
            guard let data = try? storage.read(key, synchronized: false),
                  (try? expired(data, key: key)) == true else { continue }
            try remove(key)
        }
    }

    private func expired(_ data: Data, key: String) throws -> Bool {
        if TypedInvitationStore.isRecord(key) { return try TypedInvitationStore.expired(data, key: key) }
        if key.hasPrefix(Self.intent) {
            return try JSONDecoder().decode(Claim.self, from: data).expiresAt <= .now
        }
        if key.hasPrefix(Self.seen) || key.hasPrefix(Self.closed) {
            return try JSONDecoder().decode(Observation.self, from: data).expiresAt <= .now
        }
        guard let entry = try? JSONDecoder().decode(Entry.self, from: data) else { return true }
        return (try? PrivatePairingInvitation(url: entry.url)) == nil
    }

    private func remove(_ key: String) throws {
        try (storage as? any PrivateInvitationRemoving)?.removePrivateInvitationItem(named: key)
    }

    private func name(_ id: UUID) -> String { Self.prefix + id.encryptionID }

    private func item(_ prefix: String, _ id: UUID) throws -> Data? {
        try storage.read(prefix + id.encryptionID, synchronized: false)
    }

    private func entry(_ id: UUID) throws -> Entry? {
        guard let value = try storage.read(name(id), synchronized: false) else { return nil }
        return try JSONDecoder().decode(Entry.self, from: value)
    }

    package func save(_ value: some Encodable, name: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(value)
        if let present = try storage.read(name, synchronized: false) {
            guard present == data else { throw ContentProtectionError.conflictingRevision }
        } else {
            try storage.insert(data, name: name, synchronized: false)
        }
        guard try storage.read(name, synchronized: false) == data else {
            throw ContentProtectionError.conflictingRevision
        }
    }
}

private nonisolated extension PrivatePairingInvitation {
    func expires(with date: Date) -> Bool {
        // The wire format truncates to seconds. A server date must refer
        // to this same second, including roundoff to the next millisecond.
        abs(expiresAt.timeIntervalSince(date)) <= 1
    }
}
