import Foundation

nonisolated struct EncryptionGateway: EncryptionRemote, TypedInvitationRelay {
    private struct Proposal: Encodable {
        let epoch: RelationshipEpoch
    }

    let client: PaeoniaConvexClient
    var receivedDirectory: (@MainActor @Sendable (EncryptionDirectory) -> Void)?

    var invitationOrigin: String { client.deploymentURL.absoluteString }

    func exchange(_ message: TypedInvitation.Message) async throws {
        try await client.mutation("typedInvites:exchange", args: message)
    }

    func directory() async throws -> EncryptionDirectory {
        let directory: EncryptionDirectory = try await client.query("encryption:directory_state")
        await receivedDirectory?(directory)
        return directory
    }

    func create(_ creation: VaultCreation) async throws {
        try await client.mutation("encryption:create_vault", args: creation)
    }

    func replace(_ change: VaultReplacement) async throws {
        try await client.mutation("encryption:replace_vault", args: change)
    }

    func request(_ proposal: DeviceProposal) async throws -> EncryptionRequest {
        try await client.mutation("encryption:request_device", args: proposal)
    }

    func fetchRequest(_ id: UUID) async throws -> EncryptionRequest {
        do {
            return try await client.query("encryption:device_request", args: ["id": id.encryptionID])
        } catch PaeoniaConvexError.server(code: "42501", message: _) {
            // The server refuses consumed, declined and expired requests alike.
            // The directory lists the declined ones.
            throw ContentProtectionError.expired
        }
    }

    func releasedPage(_ id: UUID, cursor: String?) async throws -> ReleasedPage {
        var args = ["id": id.encryptionID]
        args["cursor"] = cursor
        return try await client.query("encryptionHistory:released_page", args: args)
    }

    func storePage(_ upload: HistoryUpload) async throws {
        try await client.mutation("encryptionHistory:store_page", args: upload)
    }

    func historyPage(_ id: UUID, page: Int) async throws -> Data {
        struct Arguments: Encodable {
            let grantID: String
            let page: Int

            enum CodingKeys: String, CodingKey {
                case grantID = "grant_id"
                case page
            }
        }
        struct Response: Decodable { let packet: Data }
        let args = Arguments(grantID: id.encryptionID, page: page)
        let result: Response = try await client.query("encryptionHistory:read_page", args: args)
        return result.packet
    }

    func acceptHistory(_ id: UUID, receipt: String) async throws {
        try await client.mutation("encryptionHistory:accept_history", args: ["id": id.encryptionID, "receipt": receipt])
    }

    func decline(_ id: UUID) async throws {
        try await client.mutation("encryption:decline_device", args: ["id": id.encryptionID])
    }

    func approve(_ approval: DeviceApproval) async throws {
        try await client.mutation("encryption:approve_device", args: approval)
    }

    func enroll(_ enrollment: DeviceEnrollment) async throws {
        try await client.mutation("encryption:enroll_device", args: enrollment)
    }

    func propose(_ epoch: RelationshipEpoch) async throws {
        try await client.mutation("encryption:propose_epoch", args: Proposal(epoch: epoch))
    }

    func accept(_ acceptance: EpochAcceptance) async throws {
        try await client.mutation("encryption:accept_epoch", args: acceptance)
    }

    func restore(_ receipt: EpochRestoration) async throws {
        try await client.mutation("encryption:restore_epoch", args: receipt)
    }

    func restoreArchives(_ repair: VaultRestoration) async throws {
        try await client.mutation("encryption:restore_archives", args: repair)
    }
}
