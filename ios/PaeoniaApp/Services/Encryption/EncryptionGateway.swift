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

    func resume(_ presence: InstallationPresence) async throws {
        try await client.mutation("encryption:resume_device", args: presence)
    }

    /// Takes this installation off the person's device list on their other
    /// devices. Call it before signing out of Clerk, while requests still carry
    /// the account's token. It waits at most `timeout` and never fails sign-out.
    /// Offline, or with no open keys, the installation stays listed until it
    /// signs in again or the person removes their other devices.
    static func signOutInstallation(
        client: PaeoniaConvexClient, encryption: PaeoniaEncryption = .shared, timeout: Duration = .seconds(3)
    ) async {
        guard let presence = try? encryption.signOutStatement() else { return }
        encryption.beginSignOut()
        await withTaskGroup(of: Void.self) { group in
            group.addTask { try? await client.mutation("encryption:sign_out_device", args: presence) }
            group.addTask { try? await Task.sleep(for: timeout) }
            await group.next()
            group.cancelAll()
        }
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
