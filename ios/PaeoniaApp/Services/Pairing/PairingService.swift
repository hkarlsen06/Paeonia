import Foundation

protocol PairingServicing: Actor {
    func createInvite(
        operation: PairingClientOperation,
        expiresAt: Date
    ) async throws -> PairingInvite

    func validateInvite(_ invite: PairingInvite) async throws -> PairingInviteValidation

    func previewInvite(codeInput: String) async throws -> PairingInvitePreview?

    func rotateInvite(
        currentInvite: PairingInvite,
        operation: PairingClientOperation,
        expiresAt: Date
    ) async throws -> PairingInvite

    /// With `restore`, asks to bring back what the two had, when they were a couple before.
    func acceptInvite(
        codeInput: String,
        operation: PairingClientOperation,
        startedOn: PairingStartDate?,
        restore: Bool,
        privateInviteID: UUID?
    ) async throws -> PairingJoinResult

    func leaveRelationship(operation: PairingClientOperation) async throws -> Bool
}

/// The inviter's side of bringing back an ended relationship.
protocol RelationshipRestoreAnswering: Actor {
    /// Answers `request`, the one this person saw. The server pairs nobody when someone
    /// else's request has taken its place.
    func answerRestore(
        _ request: RemoteRestoreRequest,
        restore: Bool,
        operation: PairingClientOperation
    ) async throws -> RelationshipRestoreAnswer
}

actor RemotePairingService: PairingServicing, RelationshipRestoreAnswering {
    private let gateway: any PairingGateway

    init(gateway: any PairingGateway) {
        self.gateway = gateway
    }

    static func live() throws -> RemotePairingService {
        let client = try PaeoniaConvexClientProvider.shared.client()
        return RemotePairingService(gateway: LivePairingGateway(client: client))
    }

    func createInvite(
        operation: PairingClientOperation,
        expiresAt: Date
    ) async throws -> PairingInvite {
        let created = try await gateway.createInvite(operation: operation, expiresAt: expiresAt)
        return try Self.invite(created, expiresAt: expiresAt)
    }

    func validateInvite(_ invite: PairingInvite) async throws -> PairingInviteValidation {
        let inviteCode = try PairingInviteCode.normalized(invite.code)
        return try await gateway.validateInvite(inviteID: invite.id, inviteCode: inviteCode)
    }

    func previewInvite(codeInput: String) async throws -> PairingInvitePreview? {
        let inviteCode = try PairingInviteCode.normalized(codeInput)
        return try await gateway.previewInvite(inviteCode: inviteCode)
    }

    func rotateInvite(
        currentInvite: PairingInvite,
        operation: PairingClientOperation,
        expiresAt: Date
    ) async throws -> PairingInvite {
        let created = try await gateway.rotateInvite(
            currentInviteID: currentInvite.id,
            operation: operation,
            expiresAt: expiresAt
        )
        return try Self.invite(created, expiresAt: expiresAt)
    }

    private static func invite(_ created: CreatedPairingInvite, expiresAt: Date) throws -> PairingInvite {
        let code = try PairingInviteCode.normalized(created.code)
        // Legacy rotation receipts omit the expiry. Use the same millisecond
        // rounding as the request before binding both devices to its second.
        let onWire = PaeoniaConvexClient.formatISO8601(expiresAt)
        guard let expiry = created.expiresAt ?? PaeoniaConvexClient.parseISO8601(onWire) else {
            throw ContentProtectionError.malformed
        }
        return PairingInvite(
            id: created.id,
            code: code,
            joinURL: try PairingJoinURL.make(inviteCode: code),
            expiresAt: expiry
        )
    }

    func acceptInvite(
        codeInput: String,
        operation: PairingClientOperation,
        startedOn: PairingStartDate?,
        restore: Bool,
        privateInviteID: UUID? = nil
    ) async throws -> PairingJoinResult {
        let inviteCode = try PairingInviteCode.normalized(codeInput)
        let coupleID = try await gateway.acceptInvite(
            inviteCode: inviteCode,
            operation: operation,
            startedOn: startedOn,
            restore: restore,
            privateInviteID: privateInviteID
        )

        return coupleID.map { .paired(coupleID: $0) } ?? .waitingForPartner
    }

    func answerRestore(
        _ request: RemoteRestoreRequest,
        restore: Bool,
        operation: PairingClientOperation
    ) async throws -> RelationshipRestoreAnswer {
        try await gateway.answerRestore(request, restore: restore, operation: operation)
    }

    func leaveRelationship(operation: PairingClientOperation) async throws -> Bool {
        try await gateway.leaveRelationship(operation: operation)
    }
}
