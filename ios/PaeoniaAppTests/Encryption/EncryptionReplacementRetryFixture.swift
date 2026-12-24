import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

/// The approval half of the directory, checked the way `encryption.ts` checks
/// it, on top of the vault and epoch rows in `RestoreDirectory`.
actor ApprovalBoard {
    enum Lost: Error { case beforeCommit, afterCommit }

    let server: RestoreDirectory
    private(set) var requests: [UUID: EncryptionRequest] = [:]
    private(set) var approvals = 0
    /// Every replacement that reached the directory, including ones lost before commit.
    private(set) var replacements: [VaultReplacement] = []
    private var losses = 0
    private var dropReply = false
    private var released: [String] = []
    private var pages: [UUID: [Int: (request: UUID, packet: Data)]] = [:]
    /// Declined requests and the person who asked.
    private var declinedBy: [UUID: UUID] = [:]

    init(server: RestoreDirectory) { self.server = server }

    func loseNextReplacement() { losses += 1 }
    func loseNextReply() { dropReply = true }

    /// A dishonest directory clears an approval so the approver is asked again,
    /// now listing `envelopes` as released.
    func reopen(_ id: UUID, serving envelopes: [String]) {
        requests[id]?.approval = nil
        requests[id]?.approvedBy = nil
        requests[id]?.signature = nil
        requests[id]?.historyID = nil
        released = envelopes
    }

    func releasedPage(_ id: UUID) throws -> ReleasedPage {
        try #require(requests[id] != nil)
        return ReleasedPage(envelopes: released, cursor: nil)
    }

    func store(_ upload: HistoryUpload, by user: UUID) throws {
        let request = try #require(requests[upload.id])
        try #require(request.approverID == user && request.approval == nil)
        try #require(pages[upload.grantID]?[upload.page] == nil)
        pages[upload.grantID, default: [:]][upload.page] = (upload.id, upload.packet)
    }

    func page(_ grant: UUID, _ index: Int) throws -> Data {
        try #require(pages[grant]?[index]).packet
    }

    func visible(to user: UUID) -> [EncryptionRequest] {
        requests.values.filter { request in
            guard request.approverID == user, request.consumedAt == nil, let expiry = try? request.expiration else {
                return false
            }
            return expiry > .now
        }
    }

    func open(_ proposal: DeviceProposal, for user: UUID) async throws -> EncryptionRequest {
        let state = await server.state
        let device = proposal.device
        let message = ["begin1", proposal.scope.rawValue, device.transcript, proposal.commitment.base64EncodedString()]
        try message.joined(separator: ".").verify(
            signature: proposal.proof, key: P256.Signing.PublicKey(x963Representation: device.signingKey)
        )
        let people = state.people
        let owner = try #require(try people[user]?.current())
        let approver: EncryptionAccount
        var couple: UUID?
        var epoch: UUID?
        switch proposal.scope {
        case .personal:
            try #require(device.archiveID == owner.archiveID)
            approver = owner
        case .released, .history:
            let partner = try #require(people.keys.first { $0 != user })
            approver = try #require(try people[partner]?.current())
            couple = state.couple
            epoch = try #require(state.epochs.last { $0.endedAt == nil && $0.acceptedBy != nil }).id
        }
        let request = EncryptionRequest(
            id: UUID(), userID: user, archiveID: owner.archiveID, device: device, commitment: proposal.commitment,
            scope: proposal.scope, challenge: UUID(), coupleID: couple, epochID: epoch, approverID: approver.userID,
            approverArchiveID: approver.archiveID,
            expiresAt: Date().addingTimeInterval(600).ISO8601Format(.init(includingFractionalSeconds: true))
        )
        requests[request.id] = request
        return request
    }

    func fetch(_ id: UUID) throws -> EncryptionRequest {
        guard let request = requests[id], request.consumedAt == nil, try request.expiration > .now else {
            throw ContentProtectionError.expired
        }
        return request
    }

    func approve(_ approval: DeviceApproval, by user: UUID) async throws {
        let state = await server.state
        var request = try #require(requests[approval.id])
        try #require(request.approverID == user && request.approval == nil && request.consumedAt == nil)
        let approver = try #require(state.people[user])
        let device = try approver.device(approval.deviceID)
        let root = try #require(try approver.current())
        try #require(root.archiveID == request.approverArchiveID)
        let packet = approval.approval.base64EncodedString()
        var fields = ["approve1", try request.transcript, device.id.encryptionID, packet]
        if let history = approval.historyID {
            let grant = try #require(UUID(uuidString: history))
            try #require(request.scope != .personal && pages[grant]?[0]?.request == request.id)
            fields.append(history)
        }
        try fields.joined(separator: ".").verify(signature: approval.signature, key: device.verified(under: root).key)
        request.approval = approval.approval
        request.approvedBy = approval.deviceID
        request.signature = approval.signature
        request.historyID = approval.historyID.flatMap(UUID.init(uuidString:))
        requests[request.id] = request
        approvals += 1
    }

    /// Mirrors `replace_vault` for a released authorization. Returns the
    /// request to consume once the vault rows commit.
    func admit(_ change: VaultReplacement) async throws -> UUID? {
        replacements.append(change)
        if losses > 0 {
            losses -= 1
            throw Lost.beforeCommit
        }
        guard change.authorization.kind == "released" else { return nil }
        let state = await server.state
        let owner = change.account.userID
        let previous = try #require(try state.people[owner]?.current())
        let id = try #require(change.authorization.requestID.flatMap(UUID.init(uuidString:)))
        let request = try #require(requests[id])
        try #require(request.userID == owner && request.scope == .released && request.consumedAt == nil)
        try #require(request.approval != nil && request.device.transcript == change.device.transcript)
        let approver = try #require(state.people[request.approverID])
        let root = try #require(try approver.current())
        try #require(root.archiveID == request.approverArchiveID)
        _ = try approver.device(try #require(request.approvedBy)).verified(under: root)
        let signature = try #require(change.account.signature)
        let certificate = try #require(change.device.certificate)
        let message = [
            "replace1", "released", previous.archiveID.encryptionID, signature.base64EncodedString(),
            certificate.base64EncodedString(), try request.transcript.transcriptHash
        ].joined(separator: ".")
        try message.verify(signature: change.proof, key: change.device.verified(under: change.account).key)
        return id
    }

    func consume(_ id: UUID) {
        requests[id]?.consumedAt = Date().ISO8601Format(.init(includingFractionalSeconds: true))
        requests[id]?.approval = nil
    }

    func finishReplacement(_ id: UUID) async throws {
        let request = try #require(requests[id])
        if let grant = request.historyID {
            // installVault attaches the approved page series to this archive only.
            var snapshot = await server.state
            var owner = try #require(snapshot.people[request.userID])
            try #require(try owner.current()?.archiveID == request.device.archiveID)
            owner.historyID = grant
            snapshot.people[request.userID] = owner
            await server.rewind(snapshot)
        }
        consume(id)
        if dropReply {
            dropReply = false
            throw Lost.afterCommit
        }
    }

    /// Like `decline_device`: the request is refused from now on, and the
    /// asker's directory lists it as declined.
    func decline(_ id: UUID, by user: UUID) throws {
        let request = try #require(requests[id])
        try #require(request.userID == user || request.approverID == user)
        requests[id] = nil
        declinedBy[id] = request.userID
    }

    func declined(by user: UUID) -> [UUID]? {
        let ids = declinedBy.filter { $0.value == user }.map(\.key)
        return ids.isEmpty ? nil : ids
    }

    func enroll(_ enrollment: DeviceEnrollment, for user: UUID) async throws {
        let request = try #require(requests[enrollment.id])
        try #require(request.scope == .personal && request.userID == user && request.consumedAt == nil)
        try #require(request.device.transcript == enrollment.device.transcript)
        var snapshot = await server.state
        let person = try #require(snapshot.people[user])
        let account = try #require(try person.current())
        let signer = try enrollment.device.verified(under: account)
        let certificate = try #require(enrollment.device.certificate)
        let claim = ["claim1", try request.transcript, certificate.base64EncodedString()]
        try claim.joined(separator: ".").verify(signature: enrollment.proof, key: signer.key)
        var device = enrollment.device
        device.createdAt = "2026-12-14T02:00:00.000Z"
        var enrolled = EncryptionPerson(userID: user, accounts: person.accounts, devices: person.devices + [device])
        enrolled.installation = person.installation
        enrolled.historyUpdate = person.historyUpdate
        snapshot.people[user] = enrolled
        // `rewind` is the fixture's only whole-state write. It also clears its attempt log.
        await server.rewind(snapshot)
        consume(request.id)
    }
}

/// A `RestorePhone` that can ask for, approve and complete transfers.
nonisolated struct ApprovingPhone: EncryptionRemote {
    let phone: RestorePhone
    let board: ApprovalBoard

    var vault: EncryptionVault { EncryptionVault(user: phone.user, storage: phone.storage) }

    /// One coordinator kept across calls, as the app keeps it while a request waits.
    func coordinator(
        endOtherSignIns: @escaping @Sendable () async throws -> Void = {}
    ) -> EncryptionCoordinator {
        EncryptionCoordinator(vault: vault, remote: self, endOtherSignIns: endOtherSignIns)
    }

    func resolve(_ action: EncryptionAction = .refresh) async throws -> EncryptionResolution {
        try await coordinator().resolve(action)
    }

    func directory() async -> EncryptionDirectory {
        let base = await phone.directory()
        return EncryptionDirectory(
            account: base.account, partner: base.partner, coupleID: base.coupleID, epochs: base.epochs,
            requests: await board.visible(to: phone.user), declinedRequests: await board.declined(by: phone.user)
        )
    }

    func create(_ creation: VaultCreation) async { await phone.create(creation) }
    func propose(_ epoch: RelationshipEpoch) async throws { try await phone.propose(epoch) }
    func accept(_ acceptance: EpochAcceptance) async throws { try await phone.accept(acceptance) }
    func restore(_ receipt: EpochRestoration) async throws { try await phone.restore(receipt) }
    func restoreArchives(_ repair: VaultRestoration) async throws { try await phone.restoreArchives(repair) }
    func resume(_ presence: InstallationPresence) async throws { try await phone.resume(presence) }

    func replace(_ change: VaultReplacement) async throws {
        let consumed = try await board.admit(change)
        try await phone.replace(change)
        if let consumed { try await board.finishReplacement(consumed) }
    }

    func request(_ proposal: DeviceProposal) async throws -> EncryptionRequest {
        try await board.open(proposal, for: phone.user)
    }

    func fetchRequest(_ id: UUID) async throws -> EncryptionRequest { try await board.fetch(id) }
    func approve(_ approval: DeviceApproval) async throws { try await board.approve(approval, by: phone.user) }
    func enroll(_ enrollment: DeviceEnrollment) async throws { try await board.enroll(enrollment, for: phone.user) }
    func releasedPage(_ id: UUID, cursor: String?) async throws -> ReleasedPage {
        try #require(cursor == nil)
        return try await board.releasedPage(id)
    }

    func storePage(_ upload: HistoryUpload) async throws { try await board.store(upload, by: phone.user) }
    func historyPage(_ id: UUID, page: Int) async throws -> Data { try await board.page(id, page) }
    func acceptHistory(_ id: UUID, receipt: String) throws { throw RestoreError.unexpected }
    func decline(_ id: UUID) async throws { try await board.decline(id, by: phone.user) }
}
