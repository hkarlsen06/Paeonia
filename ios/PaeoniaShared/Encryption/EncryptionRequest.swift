import CryptoKit
import Foundation

package nonisolated enum RecoveryScope: String, Codable, Sendable {
    case personal
    case released
    /// Grant to a previously approved installation, with no new account or device.
    case history
}

/// A code is compared on the two devices. It covers both new public keys and
/// this exact request, including the expiry and who is allowed to approve it.
package nonisolated struct EncryptionRequest: Codable, Sendable {
    package let id: UUID
    package let userID: UUID
    package let archiveID: UUID
    package let device: EncryptionDevice
    let commitment: Data
    package let scope: RecoveryScope
    let challenge: UUID
    package let coupleID: UUID?
    package let epochID: UUID?
    let approverID: UUID
    let approverArchiveID: UUID
    package let expiresAt: String
    package var approval: Data?
    var approvedBy: UUID?
    package var signature: Data?
    var consumedAt: String?
    var historyID: UUID?

    package init(
        id: UUID,
        userID: UUID,
        archiveID: UUID,
        device: EncryptionDevice,
        commitment: Data,
        scope: RecoveryScope,
        challenge: UUID,
        coupleID: UUID?,
        epochID: UUID?,
        approverID: UUID,
        approverArchiveID: UUID,
        expiresAt: String,
        approval: Data? = nil,
        approvedBy: UUID? = nil,
        signature: Data? = nil,
        consumedAt: String? = nil,
        historyID: UUID? = nil
    ) {
        self.id = id
        self.userID = userID
        self.archiveID = archiveID
        self.device = device
        self.commitment = commitment
        self.scope = scope
        self.challenge = challenge
        self.coupleID = coupleID
        self.epochID = epochID
        self.approverID = approverID
        self.approverArchiveID = approverArchiveID
        self.expiresAt = expiresAt
        self.approval = approval
        self.approvedBy = approvedBy
        self.signature = signature
        self.consumedAt = consumedAt
        self.historyID = historyID
    }

    enum CodingKeys: String, CodingKey {
        case id, device, scope, challenge, commitment, approval, signature
        case userID = "user_id"
        case archiveID = "archive_id"
        case coupleID = "couple_id"
        case epochID = "epoch_id"
        case approverID = "approver_id"
        case approverArchiveID = "approver_archive_id"
        case expiresAt = "expires_at"
        case approvedBy = "approved_by"
        case consumedAt = "consumed_at"
        case historyID = "history_id"
    }

    package var expiration: Date {
        get throws { try Date(expiresAt, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }
    }

    package var transcript: String {
        get throws {
            let millis = Int64((try expiration.timeIntervalSince1970 * 1_000).rounded())
            return [
                "request1", id.encryptionID, userID.encryptionID, archiveID.encryptionID, scope.rawValue,
                approverID.encryptionID, approverArchiveID.encryptionID, coupleID?.encryptionID ?? "-",
                epochID?.encryptionID ?? "-", challenge.encryptionID, String(millis), device.transcript,
                commitment.base64EncodedString()
            ].joined(separator: ".")
        }
    }

    package func check(now: Date = Date()) throws {
        let until = try expiration.timeIntervalSince(now)
        guard consumedAt == nil, until > 0, until <= 660 else { throw ContentProtectionError.expired }
        guard commitment.count == 32, device.userID == userID, device.certificate == nil, device.revokedAt == nil else {
            throw ContentProtectionError.wrongContext
        }
        switch scope {
        case .personal:
            guard approverID == userID, approverArchiveID == archiveID, device.archiveID == archiveID,
                  coupleID == nil, epochID == nil else { throw ContentProtectionError.wrongContext }
        case .released, .history:
            guard approverID != userID, (scope == .history) == (device.archiveID == archiveID),
                  coupleID != nil, epochID != nil else {
                throw ContentProtectionError.wrongContext
            }
        }
    }

    func validateProposal(_ keys: InstallationKeys, owner: EncryptionAccount, expectedScope: RecoveryScope) throws {
        try check()
        let local = try keys.proposal(userID: owner.userID, archiveID: device.archiveID)
        guard userID == owner.userID, archiveID == owner.archiveID, device.transcript == local.transcript,
              scope == expectedScope else { throw ContentProtectionError.wrongContext }
    }

    /// Only approval for another installation of the same owner can carry a personal key.
    package enum Contents {
        case personal(secret: SymmetricKey, pins: [EncryptionPin])
        case partner(HistoryGrant?)
    }

    package func authorize(
        code entered: String, on keys: InstallationKeys, session: EncryptionSession,
        approver: EncryptionAccount, contents: Contents
    ) throws -> DeviceApproval {
        try check()
        let code = try TransferCode(entered: entered)
        try code.validate(self, under: approver)
        guard approval == nil, approvedBy == nil, signature == nil, keys.id == session.identity.deviceID,
              session.identity.userID == approverID, session.archiveID == approverArchiveID else {
            throw ContentProtectionError.unverified
        }
        let payload: Data
        let grantID: UUID?
        switch (scope, contents) {
        case let (.personal, .personal(personalSecret, pins)):
            guard personalSecret.bitCount == 256 else { throw ContentProtectionError.missingKey }
            grantID = nil
            let currentPins = try EncryptionPin.transferHeads(pins, owner: approver)
            let transfer = PersonalTransfer(secret: personalSecret.encryptionBytes, pins: currentPins)
            payload = try JSONEncoder().encode(transfer)
        case let (.released, .partner(grant)), let (.history, .partner(grant)):
            grantID = grant?.id
            guard session.identity.coupleID == coupleID, session.identity.epochID == epochID,
                  session.identity.partnerID == userID else { throw ContentProtectionError.wrongContext }
            payload = try JSONEncoder().encode(ReleasedHistory(session: session, grant: grant))
        default:
            throw ContentProtectionError.wrongContext
        }
        let wrapped = try code.wrap(payload, for: self, from: keys)
        let message = try approvalMessage(deviceID: keys.id, packet: wrapped, grantID: grantID)
        return try DeviceApproval(
            id: id, deviceID: keys.id, approval: wrapped, signature: message.signed(by: keys.signing),
            historyID: grantID?.encryptionID
        )
    }

    func unwrap(
        with keys: InstallationKeys, approver: EncryptionPerson, original: EncryptionRequest, code: TransferCode
    ) throws -> Data {
        guard try transcript == original.transcript, let approval else { throw ContentProtectionError.wrongContext }
        let (issuer, root) = try verifiedApproval(from: approver)
        try code.validate(self, under: root)
        return try code.open(approval, for: self, using: keys, from: issuer)
    }

    func verifiedApproval(from approver: EncryptionPerson) throws -> (EncryptionDevice, EncryptionAccount) {
        try check()
        guard let approval, let approvedBy, let signature,
              approver.userID == approverID, let root = try approver.current(),
              root.archiveID == approverArchiveID else {
            throw ContentProtectionError.wrongContext
        }
        let issuer = try approver.device(approvedBy)
        let signer = try issuer.verified(under: root)
        let message = try approvalMessage(deviceID: approvedBy, packet: approval, grantID: historyID)
        try message.verify(signature: signature, key: signer.key)
        return (issuer, root)
    }

    private func approvalMessage(deviceID: UUID, packet: Data, grantID: UUID?) throws -> String {
        var fields = ["approve1", try transcript, deviceID.encryptionID, packet.base64EncodedString()]
        if let grantID { fields.append(grantID.encryptionID) }
        return fields.joined(separator: ".")
    }
}

nonisolated struct PersonalTransfer: Codable, Sendable {
    let secret: Data
    let pins: [EncryptionPin]
}

package nonisolated struct DeviceApproval: Encodable, Sendable {
    @EncryptionID package var id: UUID
    @EncryptionID package var deviceID: UUID
    package let approval: Data
    package let signature: Data
    let historyID: String?

    enum CodingKeys: String, CodingKey {
        case id, approval, signature
        case deviceID = "device_id"
        case historyID = "history_id"
    }
}

/// The partner route has no representation for an account key, private signing
/// key, iCloud secret or an epoch outside the verified relationship.
package nonisolated struct ReleasedHistory: Codable, Sendable {
    package let coupleID: UUID
    package let epochID: UUID
    package let epochs: [UUID: Data]
    package let grant: HistoryGrant?

    package init(session: EncryptionSession, grant: HistoryGrant? = nil) throws {
        guard let couple = session.identity.coupleID, let current = session.identity.epochID,
              session.epochs[current] != nil else { throw ContentProtectionError.unverified }
        coupleID = couple
        epochID = current
        self.grant = grant
        var shared = session.released.mapValues(\.encryptionBytes)
        for id in session.epochs.keys { shared[id] = try session.sharedKey(for: id).encryptionBytes }
        epochs = shared
    }

    package func validated(
        for request: EncryptionRequest, directory: EncryptionDirectory
    ) throws -> [UUID: SymmetricKey] {
        let pair = try directory.activePair()
        guard request.scope != .personal, coupleID == request.coupleID, epochID == request.epochID,
              pair.coupleID == coupleID, pair.active?.id == epochID, pair.peer.userID == request.approverID,
              pair.peer.archiveID == request.approverArchiveID, epochs[epochID] != nil else {
            throw ContentProtectionError.wrongContext
        }
        guard grant?.id == request.historyID else { throw ContentProtectionError.wrongContext }
        if let grant, try grant.requestHash != request.transcript.transcriptHash {
            throw ContentProtectionError.wrongContext
        }
        let eligible = Set(pair.epochs.filter { $0.acceptance != nil }.map(\.id))
        guard Set(epochs.keys).isSubset(of: eligible), epochs.values.allSatisfy({ $0.count == 32 }) else {
            throw ContentProtectionError.wrongContext
        }
        return epochs.mapValues { SymmetricKey(data: $0) }
    }
}
