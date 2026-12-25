import Foundation

nonisolated protocol RelationshipStartedOnGateway: Actor {
    func setStartedOn(
        _ startedOn: PairingStartDate,
        operation: SyncClientOperation
    ) async throws -> String
}

actor LiveRelationshipStartedOnGateway: RelationshipStartedOnGateway {
    private let client: PaeoniaConvexClient
    private let isSignedIn: PaeoniaSignedInCheck

    init(client: PaeoniaConvexClient, isSignedIn: @escaping PaeoniaSignedInCheck = PaeoniaSignedIn.live) {
        self.client = client
        self.isSignedIn = isSignedIn
    }

    func setStartedOn(
        _ startedOn: PairingStartDate,
        operation: SyncClientOperation
    ) async throws -> String {
        // The backend authorizes with the session. Fail locally when auth is absent so
        // the durable pending operation retries after the session is restored.
        try await PaeoniaSignedIn.require(isSignedIn)

        return try await client.mutation(
            "relationship:set_couple_started_on",
            args: SetRelationshipStartedOnRequest(startedOn: startedOn, operation: ClientOperationFields(operation))
        )
    }
}

nonisolated private struct SetRelationshipStartedOnRequest: Encodable {
    let startedOn: PairingStartDate
    let operation: ClientOperationFields

    enum CodingKeys: String, CodingKey {
        case startedOn = "p_started_on"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(startedOn.rawValue, forKey: .startedOn)
        try operation.encode(to: encoder)
    }
}
