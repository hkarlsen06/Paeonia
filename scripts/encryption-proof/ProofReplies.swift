import Foundation

/// Lose a reply only after the real local deployment has committed. Each
/// interrupted operation has to recover through the ordinary refresh path.
actor ProofReplies: EncryptionRemote {
    struct LostReply: Error {}
    private let remote: EncryptionGateway
    private var armed = false
    private var preventCommit = false

    struct LostRequest: Error {}
    func dropNextRequest() { preventCommit = true }

    init(client: PaeoniaConvexClient) {
        remote = EncryptionGateway(client: client)
    }

    func dropNextCompletion() { armed = true }

    private func completed() throws {
        guard armed else { return }
        armed = false
        throw LostReply()
    }

    func enroll(_ enrollment: DeviceEnrollment) async throws {
        try await remote.enroll(enrollment)
        try completed()
    }

    func replace(_ change: VaultReplacement) async throws {
        if preventCommit {
            preventCommit = false
            throw LostRequest()
        }
        try await remote.replace(change)
        try completed()
    }

    func acceptHistory(_ id: UUID, receipt: String) async throws {
        try await remote.acceptHistory(id, receipt: receipt)
        try completed()
    }

    func directory() async throws -> EncryptionDirectory { try await remote.directory() }
    func create(_ creation: VaultCreation) async throws { try await remote.create(creation) }
    func request(_ proposal: DeviceProposal) async throws -> EncryptionRequest { try await remote.request(proposal) }
    func fetchRequest(_ id: UUID) async throws -> EncryptionRequest { try await remote.fetchRequest(id) }
    func releasedPage(_ id: UUID, cursor: String?) async throws -> ReleasedPage {
        try await remote.releasedPage(id, cursor: cursor)
    }
    func storePage(_ upload: HistoryUpload) async throws { try await remote.storePage(upload) }
    func historyPage(_ id: UUID, page: Int) async throws -> Data { try await remote.historyPage(id, page: page) }
    func decline(_ id: UUID) async throws { try await remote.decline(id) }
    func approve(_ approval: DeviceApproval) async throws { try await remote.approve(approval) }
    func propose(_ epoch: RelationshipEpoch) async throws {
        try await remote.propose(epoch)
        try completed()
    }
    func accept(_ acceptance: EpochAcceptance) async throws {
        try await remote.accept(acceptance)
        try completed()
    }
    func restore(_ receipt: EpochRestoration) async throws { try await remote.restore(receipt) }
    func restoreArchives(_ repair: VaultRestoration) async throws { try await remote.restoreArchives(repair) }
}

extension Phone {
    func loseCompletion() async throws {
        await replies.dropNextCompletion()
        do {
            try await update()
            throw Proof.Failure(check: "Completion was expected to have been lost")
        } catch is ProofReplies.LostReply {}
    }
}
