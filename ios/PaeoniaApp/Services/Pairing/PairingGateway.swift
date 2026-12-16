import Foundation

/// An invite the server made. The server picks the code.
nonisolated struct CreatedPairingInvite: Decodable, Equatable {
    let id: UUID
    let code: String
    /// A second device can pick up an invite with less than 30 days remaining.
    var expiresAt: Date?

    enum CodingKeys: String, CodingKey {
        case id = "invite_id"
        case code = "invite_code"
        case expiresAt = "expires_at"
    }
}

protocol PairingGateway: Actor {
    func createInvite(
        operation: PairingClientOperation,
        expiresAt: Date
    ) async throws -> CreatedPairingInvite

    func validateInvite(inviteID: UUID, inviteCode: String) async throws -> PairingInviteValidation

    func previewInvite(inviteCode: String) async throws -> PairingInvitePreview?

    func rotateInvite(
        currentInviteID: UUID,
        operation: PairingClientOperation,
        expiresAt: Date
    ) async throws -> CreatedPairingInvite

    /// Nil when the inviter is asked to bring back what the two had.
    func acceptInvite(
        inviteCode: String,
        operation: PairingClientOperation,
        startedOn: PairingStartDate?,
        restore: Bool,
        privateInviteID: UUID?
    ) async throws -> UUID?

    func answerRestore(
        _ request: RemoteRestoreRequest,
        restore: Bool,
        operation: PairingClientOperation
    ) async throws -> RelationshipRestoreAnswer

    func leaveRelationship(operation: PairingClientOperation) async throws -> Bool
}

actor LivePairingGateway: PairingGateway {
    private let client: PaeoniaConvexClient
    private let isSignedIn: PaeoniaSignedInCheck

    init(client: PaeoniaConvexClient, isSignedIn: @escaping PaeoniaSignedInCheck = PaeoniaSignedIn.live) {
        self.client = client
        self.isSignedIn = isSignedIn
    }

    func createInvite(
        operation: PairingClientOperation,
        expiresAt: Date
    ) async throws -> CreatedPairingInvite {
        try await client.mutation(
            "pairing:create_pairing_invite",
            args: CreatePairingInviteRequest(operation: operation, expiresAt: expiresAt)
        )
    }

    func validateInvite(inviteID: UUID, inviteCode: String) async throws -> PairingInviteValidation {
        let validations: [PairingInviteValidation] = try await client.query(
            "pairing:validate_my_pairing_invite",
            args: ValidatePairingInviteRequest(inviteID: inviteID, inviteCode: inviteCode)
        )

        return validations.first ?? PairingInviteValidation(
            inviteID: nil,
            status: .notFound,
            expiresAt: nil
        )
    }

    func previewInvite(inviteCode: String) async throws -> PairingInvitePreview? {
        let previews: [PairingInvitePreview] = try await client.mutation(
            "pairing:preview_pairing_invite",
            args: PreviewPairingInviteRequest(inviteCode: inviteCode)
        )

        return previews.first
    }

    func rotateInvite(
        currentInviteID: UUID,
        operation: PairingClientOperation,
        expiresAt: Date
    ) async throws -> CreatedPairingInvite {
        try await client.mutation(
            "pairing:rotate_pairing_invite",
            args: RotatePairingInviteRequest(
                currentInviteID: currentInviteID,
                operation: operation,
                expiresAt: expiresAt
            )
        )
    }

    func acceptInvite(
        inviteCode: String,
        operation: PairingClientOperation,
        startedOn: PairingStartDate?,
        restore: Bool,
        privateInviteID: UUID? = nil
    ) async throws -> UUID? {
        let result: AcceptPairingInviteResult = try await client.mutation(
            "pairing:accept_pairing_invite",
            args: AcceptPairingInviteRequest(
                inviteCode: inviteCode,
                operation: operation,
                startedOn: startedOn,
                restore: restore,
                privateInviteID: privateInviteID
            )
        )
        // The server answers a code that cannot be joined instead of failing, so that it can
        // count the try. Callers read it as the server error it stands for.
        if let refusal = result.refusal {
            throw PaeoniaConvexError.server(code: nil, message: refusal)
        }
        return result.coupleID
    }

    func answerRestore(
        _ request: RemoteRestoreRequest,
        restore: Bool,
        operation: PairingClientOperation
    ) async throws -> RelationshipRestoreAnswer {
        try await client.mutation(
            "pairing:answer_relationship_restore",
            args: AnswerRelationshipRestoreRequest(request: request, restore: restore, operation: operation)
        )
    }

    func leaveRelationship(operation: PairingClientOperation) async throws -> Bool {
        // The backend keys the leave on the signed-in user, so an anonymous request
        // would silently leave nothing. Require a session and let local-first
        // retry handle a restored auth state instead of sending it unsigned.
        try await PaeoniaSignedIn.require(isSignedIn)

        return try await client.mutation(
            "relationship:leave_relationship",
            args: LeaveRelationshipRequest(operation: operation)
        )
    }
}

nonisolated private struct CreatePairingInviteRequest: Encodable {
    let clientOperationID: UUID
    let clientID: UUID
    let clientSequence: Int64
    let localCreatedAt: Date
    let expiresAt: Date
    let reusePending = true

    init(operation: PairingClientOperation, expiresAt: Date) {
        self.clientOperationID = operation.id
        self.clientID = operation.clientID
        self.clientSequence = operation.clientSequence
        self.localCreatedAt = operation.localCreatedAt
        self.expiresAt = expiresAt
    }

    enum CodingKeys: String, CodingKey {
        case clientOperationID = "p_client_operation_id"
        case clientID = "p_client_id"
        case clientSequence = "p_client_sequence"
        case localCreatedAt = "p_local_created_at"
        case expiresAt = "p_expires_at"
        case reusePending = "p_reuse_pending"
    }
}

nonisolated private struct PreviewPairingInviteRequest: Encodable {
    let inviteCode: String

    enum CodingKeys: String, CodingKey {
        case inviteCode = "p_invite_code"
    }
}

nonisolated private struct ValidatePairingInviteRequest: Encodable {
    let inviteID: UUID
    let inviteCode: String

    enum CodingKeys: String, CodingKey {
        case inviteID = "p_invite_id"
        case inviteCode = "p_invite_code"
    }
}

nonisolated private struct RotatePairingInviteRequest: Encodable {
    let currentInviteID: UUID
    let clientOperationID: UUID
    let clientID: UUID
    let clientSequence: Int64
    let localCreatedAt: Date
    let expiresAt: Date

    init(
        currentInviteID: UUID,
        operation: PairingClientOperation,
        expiresAt: Date
    ) {
        self.currentInviteID = currentInviteID
        self.clientOperationID = operation.id
        self.clientID = operation.clientID
        self.clientSequence = operation.clientSequence
        self.localCreatedAt = operation.localCreatedAt
        self.expiresAt = expiresAt
    }

    enum CodingKeys: String, CodingKey {
        case currentInviteID = "p_current_invite_id"
        case clientOperationID = "p_client_operation_id"
        case clientID = "p_client_id"
        case clientSequence = "p_client_sequence"
        case localCreatedAt = "p_local_created_at"
        case expiresAt = "p_expires_at"
    }
}

nonisolated private struct AcceptPairingInviteResult: Decodable {
    let coupleID: UUID?
    let refusal: String?

    enum CodingKeys: String, CodingKey {
        case coupleID = "couple_id"
        case refusal
    }
}

nonisolated private struct AcceptPairingInviteRequest: Encodable {
    let inviteCode: String
    let clientOperationID: UUID
    let clientID: UUID
    let clientSequence: Int64
    let localCreatedAt: Date
    let startedOn: String?
    let restore: Bool
    let privateInviteID: UUID?

    init(
        inviteCode: String,
        operation: PairingClientOperation,
        startedOn: PairingStartDate?,
        restore: Bool,
        privateInviteID: UUID?
    ) {
        self.inviteCode = inviteCode
        self.clientOperationID = operation.id
        self.clientID = operation.clientID
        self.clientSequence = operation.clientSequence
        self.localCreatedAt = operation.localCreatedAt
        self.startedOn = startedOn?.rawValue
        self.restore = restore
        self.privateInviteID = privateInviteID
    }

    enum CodingKeys: String, CodingKey {
        case inviteCode = "p_invite_code"
        case clientOperationID = "p_client_operation_id"
        case clientID = "p_client_id"
        case clientSequence = "p_client_sequence"
        case localCreatedAt = "p_local_created_at"
        case startedOn = "p_started_on"
        case restore = "p_restore"
        case privateInviteID = "p_private_invite_id"
    }
}

nonisolated private struct AnswerRelationshipRestoreRequest: Encodable {
    let inviteID: UUID
    let requesterUserID: UUID
    let restore: Bool
    let clientOperationID: UUID
    let clientID: UUID
    let clientSequence: Int64
    let localCreatedAt: Date

    init(request: RemoteRestoreRequest, restore: Bool, operation: PairingClientOperation) {
        self.inviteID = request.inviteID
        self.requesterUserID = request.partnerUserID
        self.restore = restore
        self.clientOperationID = operation.id
        self.clientID = operation.clientID
        self.clientSequence = operation.clientSequence
        self.localCreatedAt = operation.localCreatedAt
    }

    enum CodingKeys: String, CodingKey {
        case inviteID = "p_invite_id"
        case requesterUserID = "p_requester_user_id"
        case restore = "p_restore"
        case clientOperationID = "p_client_operation_id"
        case clientID = "p_client_id"
        case clientSequence = "p_client_sequence"
        case localCreatedAt = "p_local_created_at"
    }
}

nonisolated private struct LeaveRelationshipRequest: Encodable {
    let clientOperationID: UUID
    let clientID: UUID
    let clientSequence: Int64
    let localCreatedAt: Date

    init(operation: PairingClientOperation) {
        self.clientOperationID = operation.id
        self.clientID = operation.clientID
        self.clientSequence = operation.clientSequence
        self.localCreatedAt = operation.localCreatedAt
    }

    enum CodingKeys: String, CodingKey {
        case clientOperationID = "p_client_operation_id"
        case clientID = "p_client_id"
        case clientSequence = "p_client_sequence"
        case localCreatedAt = "p_local_created_at"
    }
}
