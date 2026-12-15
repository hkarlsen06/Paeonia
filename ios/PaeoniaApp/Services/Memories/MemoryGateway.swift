import Foundation

/// Result of fetching a single memory by id. `.unsupported` lets test doubles or older
/// backends fall back cleanly to the paged `loadMemories` scan.
nonisolated enum MemorySingleLookup: Sendable {
    case row(MemoryRemoteRow)
    case notFound
    case unsupported
}

protocol MemoryGateway: Actor {
    func loadMemories(
        updatedAfter: Date?,
        cursorMemoryID: UUID?,
        limit: Int
    ) async throws -> [MemoryRemoteRow]
    func loadMemory(id: UUID) async throws -> MemorySingleLookup
    func createMemory(
        _ payload: CreateMemoryOperationPayload,
        operation: SyncClientOperation
    ) async throws -> UUID
    func updateMemory(
        _ payload: UpdateMemoryOperationPayload,
        operation: SyncClientOperation
    ) async throws -> MemoryRevisionResponse?
    func setMemoryPlace(
        _ payload: SetMemoryPlaceOperationPayload,
        operation: SyncClientOperation
    ) async throws -> MemoryRevisionResponse?
    func hideMemory(
        _ payload: HideMemoryOperationPayload,
        operation: SyncClientOperation
    ) async throws -> MemoryRevisionResponse?
    func upsertMemoryNote(
        _ payload: UpsertMemoryNoteOperationPayload,
        operation: SyncClientOperation
    ) async throws -> MemoryNoteRevisionResponse?
    func deleteMemoryNote(
        _ payload: DeleteMemoryNoteOperationPayload,
        operation: SyncClientOperation
    ) async throws
    func attachMemoryMedia(
        _ payload: AttachMemoryMediaOperationPayload,
        operation: SyncClientOperation
    ) async throws -> [UUID]
    func removeMemoryMedia(
        _ payload: RemoveMemoryMediaOperationPayload,
        operation: SyncClientOperation
    ) async throws -> UUID
}

extension MemoryGateway {
    func loadMemory(id _: UUID) -> MemorySingleLookup {
        .unsupported
    }
}

actor LiveMemoryGateway: MemoryGateway {
    private let client: PaeoniaConvexClient
    private let isSignedIn: PaeoniaSignedInCheck

    init(client: PaeoniaConvexClient, isSignedIn: @escaping PaeoniaSignedInCheck = PaeoniaSignedIn.live) {
        self.client = client
        self.isSignedIn = isSignedIn
    }

    func loadMemories(
        updatedAfter: Date?,
        cursorMemoryID: UUID?,
        limit: Int
    ) async throws -> [MemoryRemoteRow] {
        try await client.query(
            "memories:get_memories",
            args: GetMemoriesRequest(
                updatedAfter: updatedAfter,
                cursorMemoryID: cursorMemoryID,
                limit: limit
            )
        )
    }

    func loadMemory(id: UUID) async throws -> MemorySingleLookup {
        do {
            let row: MemoryRemoteRow? = try await client.query(
                "memories:get_memory",
                args: ["p_memory_id": id.uuidString.lowercased()]
            )
            guard let row else { return .notFound }
            guard row.memoryID == id else { throw ContentProtectionError.wrongContext }
            return .row(row)
        } catch let PaeoniaConvexError.server(code: nil, message)
            where message.localizedCaseInsensitiveContains("could not find public function") {
            return .unsupported
        }
    }

    func createMemory(
        _ payload: CreateMemoryOperationPayload,
        operation: SyncClientOperation
    ) async throws -> UUID {
        try await PaeoniaSignedIn.require(isSignedIn)

        return try await client.mutation(
            "memories:create_memory",
            args: CreateMemoryRequest(payload: payload, operation: operation)
        )
    }

    func updateMemory(
        _ payload: UpdateMemoryOperationPayload,
        operation: SyncClientOperation
    ) async throws -> MemoryRevisionResponse? {
        try await PaeoniaSignedIn.require(isSignedIn)

        let rows: [MemoryRevisionResponse] = try await client.mutation(
            "memories:update_memory",
            args: UpdateMemoryRequest(payload: payload, operation: operation)
        )
        return rows.first
    }

    func setMemoryPlace(
        _ payload: SetMemoryPlaceOperationPayload,
        operation: SyncClientOperation
    ) async throws -> MemoryRevisionResponse? {
        try await PaeoniaSignedIn.require(isSignedIn)

        let rows: [MemoryRevisionResponse] = try await client.mutation(
            "memories:set_memory_place",
            args: SetMemoryPlaceRequest(payload: payload, operation: operation)
        )
        return rows.first
    }

    func hideMemory(
        _ payload: HideMemoryOperationPayload,
        operation: SyncClientOperation
    ) async throws -> MemoryRevisionResponse? {
        try await PaeoniaSignedIn.require(isSignedIn)

        let rows: [MemoryRevisionResponse] = try await client.mutation(
            "memories:hide_memory",
            args: HideMemoryRequest(payload: payload, operation: operation)
        )
        return rows.first
    }

    func upsertMemoryNote(
        _ payload: UpsertMemoryNoteOperationPayload,
        operation: SyncClientOperation
    ) async throws -> MemoryNoteRevisionResponse? {
        try await PaeoniaSignedIn.require(isSignedIn)

        let rows: [MemoryNoteRevisionResponse] = try await client.mutation(
            "memories:upsert_memory_note",
            args: UpsertMemoryNoteRequest(payload: payload, operation: operation)
        )
        return rows.first
    }

    func deleteMemoryNote(
        _ payload: DeleteMemoryNoteOperationPayload,
        operation: SyncClientOperation
    ) async throws {
        try await PaeoniaSignedIn.require(isSignedIn)

        try await client.mutation(
            "memories:delete_memory_note",
            args: DeleteMemoryNoteRequest(payload: payload, operation: ClientOperationFields(operation))
        )
    }

    func attachMemoryMedia(
        _ payload: AttachMemoryMediaOperationPayload,
        operation: SyncClientOperation
    ) async throws -> [UUID] {
        try await PaeoniaSignedIn.require(isSignedIn)

        return try await client.mutation(
            "memories:attach_memory_media",
            args: AttachMemoryMediaRequest(payload: payload, operation: operation)
        )
    }

    func removeMemoryMedia(
        _ payload: RemoveMemoryMediaOperationPayload,
        operation: SyncClientOperation
    ) async throws -> UUID {
        try await PaeoniaSignedIn.require(isSignedIn)

        return try await client.mutation(
            "memories:remove_memory_media",
            args: RemoveMemoryMediaRequest(payload: payload, operation: operation)
        )
    }
}
