import CryptoKit
import Foundation

package nonisolated struct VaultCreation: Codable, Sendable {
    package let account: EncryptionAccount
    package let device: EncryptionDevice
    package let proof: Data

    package init(account: EncryptionAccount, device: EncryptionDevice, proof: Data) {
        self.account = account
        self.device = device
        self.proof = proof
    }

    package init(archive: PersonalArchive, installation: InstallationKeys, secret: SymmetricKey) throws {
        account = try archive.backup(using: secret)
        device = try archive.certify(installation)
        guard let signature = account.signature, let certificate = device.certificate else {
            throw ContentProtectionError.malformed
        }
        let message = ["create1", signature.base64EncodedString(), certificate.base64EncodedString()]
            .joined(separator: ".")
        proof = try message.signed(by: installation.signing)
    }
}

package nonisolated struct VaultReplacement: Codable, Sendable {
    package struct Authorization: Codable, Sendable {
        package let kind: String
        package var deviceID: String?
        package var signature: Data?
        package var requestID: String?
        var previousArchiveID: String?
        // Receipt only. The server computes this from the live request.
        package var requestHash: String?

        enum CodingKeys: String, CodingKey {
            case kind, signature
            case deviceID = "device_id"
            case requestID = "request_id"
            case previousArchiveID = "previous_archive_id"
        }
    }

    package enum Reason {
        case rotate(InstallationKeys)
        case released(EncryptionRequest)
        case abandon
    }

    package let account: EncryptionAccount
    package let device: EncryptionDevice
    package let proof: Data
    package let authorization: Authorization

    package init(account: EncryptionAccount, device: EncryptionDevice, proof: Data, authorization: Authorization) {
        self.account = account
        self.device = device
        self.proof = proof
        self.authorization = authorization
    }

    package init(
        archive: PersonalArchive, installation: InstallationKeys, secret: SymmetricKey,
        replacing previous: EncryptionAccount, reason: Reason
    ) throws {
        guard archive.account.userID == previous.userID,
              archive.account.predecessor == previous.transcript.transcriptHash,
              archive.account.archiveID != previous.archiveID else { throw ContentProtectionError.wrongContext }
        account = try archive.backup(using: secret)
        device = try archive.certify(installation)
        guard let signature = account.signature, let certificate = device.certificate else {
            throw ContentProtectionError.malformed
        }
        let oldID = previous.archiveID.encryptionID
        func change(_ kind: String) -> String {
            ["replace1", kind, oldID, signature.base64EncodedString(), certificate.base64EncodedString()]
            .joined(separator: ".")
        }
        let message: String
        switch reason {
        case .rotate(let old):
            message = change("rotate")
            authorization = try Authorization(
                kind: "rotate", deviceID: old.id.encryptionID, signature: message.signed(by: old.signing)
            )
        case .released(let request):
            try request.validateProposal(installation, owner: previous, expectedScope: .released)
            guard request.approval != nil, request.device.archiveID == archive.account.archiveID else {
                throw ContentProtectionError.unverified
            }
            let hash = try request.transcript.transcriptHash
            message = change("released") + "." + hash
            authorization = Authorization(kind: "released", requestID: request.id.encryptionID, requestHash: hash)
        case .abandon:
            message = change("abandon")
            authorization = Authorization(kind: "abandon", previousArchiveID: oldID)
        }
        proof = try message.signed(by: installation.signing)
    }
}

package nonisolated struct DeviceProposal: Encodable, Sendable {
    package let device: EncryptionDevice
    package let scope: RecoveryScope
    let commitment: Data
    package let proof: Data

    package init(
        installation: InstallationKeys, for account: EncryptionAccount, scope: RecoveryScope,
        code: TransferCode = TransferCode(), owner: EncryptionAccount? = nil,
        approver: EncryptionAccount? = nil, pair: VerifiedPair? = nil
    ) throws {
        device = try installation.proposal(userID: account.userID, archiveID: account.archiveID)
        self.scope = scope
        commitment = code.commitment(
            for: device, scope: scope, owner: (owner ?? account).archiveID, approver: approver ?? account,
            pair: (pair?.coupleID, pair?.active?.id)
        )
        let message = ["begin1", scope.rawValue, device.transcript, commitment.base64EncodedString()]
            .joined(separator: ".")
        proof = try message.signed(by: installation.signing)
    }
}

package nonisolated struct DeviceEnrollment: Encodable, Sendable {
    @EncryptionID package var id: UUID
    package let device: EncryptionDevice
    package let proof: Data

    package init(request: EncryptionRequest, archive: PersonalArchive, installation: InstallationKeys) throws {
        try request.validateProposal(installation, owner: archive.account, expectedScope: .personal)
        _id = EncryptionID(wrappedValue: request.id)
        device = try archive.certify(installation)
        guard let certificate = device.certificate else { throw ContentProtectionError.malformed }
        let message = ["claim1", try request.transcript, certificate.base64EncodedString()]
            .joined(separator: ".")
        proof = try message.signed(by: installation.signing)
    }
}

package nonisolated struct EpochAcceptance: Encodable, Sendable {
    @EncryptionID package var id: UUID
    @EncryptionID package var deviceID: UUID
    package let signature: Data

    enum CodingKeys: String, CodingKey {
        case id, signature
        case deviceID = "device_id"
    }
}

package nonisolated protocol EncryptionRemote: Sendable {
    func directory() async throws -> EncryptionDirectory
    func create(_ creation: VaultCreation) async throws
    func replace(_ change: VaultReplacement) async throws
    func request(_ proposal: DeviceProposal) async throws -> EncryptionRequest
    func fetchRequest(_ id: UUID) async throws -> EncryptionRequest
    func releasedPage(_ id: UUID, cursor: String?) async throws -> ReleasedPage
    func storePage(_ upload: HistoryUpload) async throws
    func historyPage(_ id: UUID, page: Int) async throws -> Data
    func acceptHistory(_ id: UUID, receipt: String) async throws
    func decline(_ id: UUID) async throws
    func approve(_ approval: DeviceApproval) async throws
    func enroll(_ enrollment: DeviceEnrollment) async throws
    func propose(_ epoch: RelationshipEpoch) async throws
    func accept(_ acceptance: EpochAcceptance) async throws
    func restore(_ receipt: EpochRestoration) async throws
    func restoreArchives(_ repair: VaultRestoration) async throws
    func resume(_ presence: InstallationPresence) async throws
}

nonisolated extension EncryptionRemote {
    /// Directories that never list a signed-out installation have nothing to undo.
    package func resume(_ presence: InstallationPresence) throws {}
}
